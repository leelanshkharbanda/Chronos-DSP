"use strict";

import { clamp, formatNumber } from "./shared.js";

// three.js palette, generated from scripts/tokens.json by `mix tokens`.
// <generated: tokens>
const SCENE3D_COLORS = {
  background: 0x0d1016,
  grid: 0x2a3446,
  gridStrong: 0x667694,
  wall: 0x94a3b8,
  wallEdge: 0xcbd5e1,
  tx: 0x38bdf8,
  rx: 0xfb923c,
  los: 0x38bdf8,
  reflection: 0xfb923c,
  diffraction: 0xa78bfa,
  transmission: 0xf472b6,
  statistical: 0x38bdf8
};
// </generated: tokens>

function pathColor3d(kind) {
  if (kind === "reflection") return SCENE3D_COLORS.reflection;
  if (kind === "diffraction") return SCENE3D_COLORS.diffraction;
  if (kind === "transmission") return SCENE3D_COLORS.transmission;
  if (kind === "statistical") return SCENE3D_COLORS.statistical;
  return SCENE3D_COLORS.los;
}

function gridStepFor(span) {
  const raw = Math.max(span, 1e-6) / 10;
  const power = Math.pow(10, Math.floor(Math.log10(raw)));
  const candidates = [1, 2, 5, 10].map((multiplier) => multiplier * power);
  return candidates.find((candidate) => candidate >= raw) || 10 * power;
}

export function isWebGL2Available() {
  try {
    const canvas = document.createElement("canvas");
    const context = window.WebGL2RenderingContext ? canvas.getContext("webgl2") : null;
    if (context) {
      const lose = context.getExtension("WEBGL_lose_context");
      if (lose) lose.loseContext();
    }
    return Boolean(window.WebGL2RenderingContext && context);
  } catch (_error) {
    return false;
  }
}

let threeModules = null;

function loadThreeModules() {
  if (!threeModules) {
    threeModules = Promise.all([
      import("three"),
      import("/assets/vendor/OrbitControls.js"),
      import("/assets/vendor/ViewHelper.js"),
      import("/assets/vendor/CSS2DRenderer.js")
    ])
      .then(([THREE, controls, helper, labels]) => ({
        THREE,
        OrbitControls: controls.OrbitControls,
        ViewHelper: helper.ViewHelper,
        CSS2DRenderer: labels.CSS2DRenderer,
        CSS2DObject: labels.CSS2DObject
      }))
      .catch((error) => {
        threeModules = null;
        throw error;
      });
  }
  return threeModules;
}

// Label contract (app.css): base .scene-3d-label plus exactly one modifier
// per kind — .is-tx / .is-rx for nodes, .is-wall for walls. Keep these kind
// strings in sync with syncNodes ("tx"/"rx") and syncWalls ("wall").
function makeLabelEl(text, kind) {
  const el = document.createElement("div");
  el.className = `scene-3d-label is-${kind}`;
  el.textContent = text;
  return el;
}

function buildStatisticalArc(points, statIndex, statTotal) {
  const a = points[0];
  const b = points[points.length - 1];
  const ax = Number(a[0]) || 0;
  const ay = Number(a[1]) || 0;
  const az = Number(a[2]) || 0;
  const bx = Number(b[0]) || 0;
  const by = Number(b[1]) || 0;
  const bz = Number(b[2]) || 0;

  if (statTotal <= 1) return [ax, ay, az, bx, by, bz];

  const dx = bx - ax;
  const dy = by - ay;
  const len = Math.max(Math.hypot(dx, dy), 1e-3);
  const nx = -dy / len;
  const ny = dx / len;
  const offset = (statIndex - (statTotal - 1) / 2) * Math.min(0.65, len * 0.08);
  const arcZ = Math.abs(statIndex - (statTotal - 1) / 2) * 0.18;

  const positions = [];
  const segments = 12;
  for (let i = 0; i <= segments; i += 1) {
    const t = i / segments;
    const arch = 4 * t * (1 - t);
    positions.push(
      ax + dx * t + nx * offset * arch,
      ay + dy * t + ny * offset * arch,
      az + (bz - az) * t + arcZ * arch
    );
  }
  return positions;
}

export const ThreeScene = {
  mounted() {
    this.THREE = null;
    this.OrbitControls = null;
    this.ViewHelper = null;
    this.CSS2DRenderer = null;
    this.CSS2DObject = null;
    this.renderer = null;
    this.labelRenderer = null;
    this.viewHelper = null;
    this.scene = null;
    this.camera = null;
    this.controls = null;
    this.world = null;
    this.grid = null;
    this.frame = null;
    this.active = false;
    this.wanted = null;
    this.loading = false;
    this.failed = false;
    this.hasFramed = false;
    this.userOrbited = false;
    this.previousMode =
      this.el.dataset.view && this.el.dataset.view !== "three_d" ? this.el.dataset.view : "top_down";
    this.pixelRatio = clamp(window.devicePixelRatio || 1, 1, 2.5);
    this.reducedMotion =
      typeof window.matchMedia === "function" &&
      window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    this.motionQuery = null;
    this.onMotionChange = null;
    this.renderQueued = false;
    this.raf = null;
    this.observer = null;
    this.width = 1;
    this.height = 1;
    this.boundsKey = "";
    this.nodes = new Map();
    this.walls = new Map();
    this.paths = new Map();
    this.materials = {};
    this.geometries = new Set();
    this.note = this.el.querySelector(".scene-3d-note");
    this.hint = this.el.querySelector(".scene-3d-hint");
    this.hudEl = this.el.querySelector(".scene-3d-hud");
    this.loadingEl = this.el.querySelector(".scene-3d-loading");
    this.resetButton = this.el.querySelector(".scene-3d-reset");

    this.onResize = this.onResize.bind(this);
    this.handleEvent("sim_frame", (frame) => {
      this.frame = frame;
      if (this.active) this.syncFrame(frame);
    });
    this.handleEvent("view_mode", ({ mode }) => this.setMode(mode));
    if (typeof window.matchMedia === "function") {
      this.motionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
      this.reducedMotion = this.motionQuery.matches;
      this.onMotionChange = (event) => {
        this.reducedMotion = event.matches;
        this.applyReducedMotion();
        this.requestRender();
      };
      if (this.motionQuery.addEventListener) {
        this.motionQuery.addEventListener("change", this.onMotionChange);
      } else if (this.motionQuery.addListener) {
        this.motionQuery.addListener(this.onMotionChange);
      }
    }
    if (this.el.dataset.view === "three_d") this.setMode("three_d");
  },

  setMode(mode) {
    if (mode === "three_d") {
      this.activate();
    } else {
      this.previousMode = mode;
      this.deactivate();
    }
  },

  pushBackMode() {
    this.pushEvent("view_mode", { mode: this.previousMode || "top_down" });
  },

  activate() {
    this.wanted = "three_d";
    if (this.failed) {
      this.showFallback();
      this.pushBackMode();
      return;
    }
    if (this.active) return;
    if (!isWebGL2Available()) {
      this.failed = true;
      this.showFallback();
      this.pushBackMode();
      return;
    }
    if (this.renderer) {
      this.active = true;
      this.show();
      this.onResize();
      this.start();
      if (this.frame) this.syncFrame(this.frame);
      return;
    }
    if (this.loading) return;
    this.loading = true;
    this.showLoading();

    loadThreeModules()
      .then(({ THREE, OrbitControls, ViewHelper, CSS2DRenderer, CSS2DObject }) => {
        this.loading = false;
        if (this.wanted !== "three_d") return;
        if (!isWebGL2Available()) {
          this.failed = true;
          this.showFallback();
          this.pushBackMode();
          return;
        }
        this.THREE = THREE;
        this.OrbitControls = OrbitControls;
        this.ViewHelper = ViewHelper;
        this.CSS2DRenderer = CSS2DRenderer;
        this.CSS2DObject = CSS2DObject;
        this.init();
        this.active = true;
        this.show();
        this.onResize();
        if (this.frame) this.syncFrame(this.frame);
        this.start();
      })
      .catch((error) => {
        this.loading = false;
        console.error("3D scene failed to load:", error);
        if (this.wanted === "three_d") {
          this.showFallback();
          this.pushBackMode();
        }
      });
  },

  show() {
    this.el.hidden = false;
    this.el.classList.remove("is-fallback");
    if (this.note) this.note.hidden = true;
    if (this.loadingEl) this.loadingEl.hidden = true;
    if (this.resetButton) this.resetButton.hidden = false;
    if (this.hudEl) this.hudEl.hidden = false;
    if (this.labelRenderer) this.labelRenderer.domElement.style.display = "";
    const canvas2d = document.getElementById("sim-canvas");
    if (canvas2d) canvas2d.hidden = true;
  },

  showLoading() {
    this.el.hidden = false;
    this.el.classList.remove("is-fallback");
    if (this.note) this.note.hidden = true;
    if (this.loadingEl) this.loadingEl.hidden = false;
    if (this.resetButton) this.resetButton.hidden = true;
    if (this.hudEl) this.hudEl.hidden = true;
    const canvas2d = document.getElementById("sim-canvas");
    if (canvas2d) canvas2d.hidden = true;
  },

  showFallback() {
    this.el.hidden = false;
    this.el.classList.add("is-fallback");
    if (this.loadingEl) this.loadingEl.hidden = true;
    if (this.resetButton) this.resetButton.hidden = true;
    if (this.hudEl) this.hudEl.hidden = true;
    const canvas2d = document.getElementById("sim-canvas");
    if (canvas2d) canvas2d.hidden = false;
    if (this.note) {
      this.note.hidden = false;
      this.note.textContent = isWebGL2Available()
        ? "3D view failed to load — showing the Canvas 2D view."
        : "3D view needs WebGL2, which this browser does not provide — showing the Canvas 2D view.";
    }
  },

  deactivate() {
    this.wanted = null;
    this.active = false;
    if (this.raf) cancelAnimationFrame(this.raf);
    this.raf = null;
    this.el.hidden = true;
    this.el.classList.remove("is-fallback");
    if (this.note) this.note.hidden = true;
    if (this.loadingEl) this.loadingEl.hidden = true;
    if (this.resetButton) this.resetButton.hidden = true;
    if (this.hudEl) this.hudEl.hidden = true;
    if (this.labelRenderer) this.labelRenderer.domElement.style.display = "none";
    const canvas2d = document.getElementById("sim-canvas");
    if (canvas2d) canvas2d.hidden = false;
  },

  init() {
    const THREE = this.THREE;

    this.renderer = new THREE.WebGLRenderer({ antialias: true, powerPreference: "high-performance" });
    this.pixelRatio = clamp(window.devicePixelRatio || 1, 1, 2.5);
    this.renderer.setPixelRatio(this.pixelRatio);
    this.renderer.setClearColor(SCENE3D_COLORS.background, 1);
    this.renderer.autoClear = false;
    this.el.appendChild(this.renderer.domElement);

    this.labelRenderer = new this.CSS2DRenderer();
    this.labelRenderer.domElement.className = "scene-3d-labels";
    this.el.appendChild(this.labelRenderer.domElement);

    this.scene = new THREE.Scene();
    this.scene.background = new THREE.Color(SCENE3D_COLORS.background);

    this.camera = new THREE.PerspectiveCamera(44, 1, 0.05, 2000);
    this.camera.up.set(0, 0, 1);

    this.controls = new this.OrbitControls(this.camera, this.renderer.domElement);
    this.controls.enableDamping = !this.reducedMotion;
    this.controls.dampingFactor = 0.08;
    this.controls.screenSpacePanning = true;
    this.controls.minPolarAngle = 0.05;
    this.controls.maxPolarAngle = Math.PI / 2 - 0.02;

    this.viewHelper = new this.ViewHelper(this.camera, this.renderer.domElement);
    this.viewHelper.setLabels("X", "Y", "Z");
    this.viewHelper.location = { top: null, bottom: 26, right: 6, left: null };

    this.onControlsStart = () => {
      this.userOrbited = true;
      if (this.hint) this.hint.classList.add("is-faded");
    };
    this.controls.addEventListener("start", this.onControlsStart);
    this.onControlsChange = () => this.requestRender();
    this.controls.addEventListener("change", this.onControlsChange);
    this.onResetView = () => this.resetView();
    if (this.resetButton) this.resetButton.addEventListener("click", this.onResetView);

    this.scene.add(new THREE.HemisphereLight(0xffffff, 0x1e293b, 1.25));
    const key = new THREE.DirectionalLight(0xffffff, 2.0);
    key.position.set(6, -8, 12);
    this.scene.add(key);
    const fill = new THREE.DirectionalLight(0x64748b, 0.85);
    fill.position.set(-8, 6, 4);
    this.scene.add(fill);

    this.world = new THREE.Group();
    this.scene.add(this.world);

    this.materials.wall = new THREE.MeshStandardMaterial({
      color: SCENE3D_COLORS.wall,
      transparent: true,
      opacity: 0.3,
      side: THREE.DoubleSide,
      roughness: 0.8,
      metalness: 0.1,
      depthWrite: false
    });
    this.materials.wallEdge = new THREE.LineBasicMaterial({
      color: SCENE3D_COLORS.wallEdge,
      transparent: true,
      opacity: 0.9
    });
    this.materials.tx = new THREE.MeshStandardMaterial({
      color: SCENE3D_COLORS.tx,
      emissive: 0x0e7490,
      emissiveIntensity: 0.65,
      roughness: 0.35
    });
    this.materials.rx = new THREE.MeshStandardMaterial({
      color: SCENE3D_COLORS.rx,
      emissive: 0x7c2d12,
      emissiveIntensity: 0.65,
      roughness: 0.35
    });
    this.materials.grid = new THREE.LineBasicMaterial({ color: SCENE3D_COLORS.grid });
    this.materials.gridStrong = new THREE.LineBasicMaterial({ color: SCENE3D_COLORS.gridStrong });

    ["los", "reflection", "diffraction", "transmission", "statistical"].forEach((kind) => {
      this.materials[kind] =
        kind === "los"
          ? new THREE.LineBasicMaterial({
              color: SCENE3D_COLORS.los,
              transparent: true,
              opacity: 0.95
            })
          : new THREE.LineDashedMaterial({
              color: pathColor3d(kind),
              dashSize: 0.18,
              gapSize: 0.12,
              transparent: true,
              opacity: kind === "statistical" ? 0.82 : 0.9
            });
    });

    this.sphereGeometry = this.trackGeometry(new THREE.SphereGeometry(1, 20, 14));
    this.stemGeometry = this.trackGeometry(new THREE.CylinderGeometry(0.5, 0.5, 1, 8));

    this.observer = new ResizeObserver(this.onResize);
    this.observer.observe(this.el);
  },

  trackGeometry(geometry) {
    this.geometries.add(geometry);
    return geometry;
  },

  releaseGeometry(geometry) {
    if (!geometry) return;
    this.geometries.delete(geometry);
    geometry.dispose();
  },

  onResize() {
    if (!this.renderer || !this.camera) return;
    const dpr = clamp(window.devicePixelRatio || 1, 1, 2.5);
    if (dpr !== this.pixelRatio) {
      this.pixelRatio = dpr;
      this.renderer.setPixelRatio(dpr);
    }
    const width = Math.max(1, Math.round(this.el.clientWidth));
    const height = Math.max(1, Math.round(this.el.clientHeight));
    if (width === this.width && height === this.height) return;
    this.width = width;
    this.height = height;
    this.camera.aspect = width / height;
    this.camera.updateProjectionMatrix();
    this.renderer.setSize(width, height, false);
    if (this.labelRenderer) this.labelRenderer.setSize(width, height);
    if (this.active && !this.userOrbited && this.frame) {
      this.frameCamera(this.frameBounds(this.frame));
    }
    if (this.reducedMotion && this.active) this.requestRender();
  },

  // Reduced-motion (D4): strictly on-demand rendering. While the OS asks for
  // reduced motion, no idle rAF loop runs; a frame is drawn only when the
  // simulation frame, a resize, a controls `change`, or a pointer interaction
  // demands one. The single transient rAF in `requestRender` places the
  // current view immediately (and lets one damped step settle), so there are
  // zero idle rAF frames between demands.
  applyReducedMotion() {
    if (!this.controls) return;
    this.controls.enableDamping = !this.reducedMotion;
    if (this.controls.autoRotate !== undefined) {
      this.controls.autoRotate = false;
    }
    if (this.reducedMotion) {
      if (this.raf) cancelAnimationFrame(this.raf);
      this.raf = null;
    } else if (this.active) {
      this.start();
    }
  },

  renderScene() {
    if (!this.active || !this.renderer || !this.scene || !this.camera) return;
    this.renderer.clear();
    this.renderer.render(this.scene, this.camera);
    if (this.viewHelper) {
      this.viewHelper.center.copy(this.controls.target);
      this.viewHelper.render(this.renderer);
    }
    if (this.labelRenderer) {
      this.labelRenderer.render(this.scene, this.camera);
    }
  },

  requestRender() {
    if (!this.reducedMotion || !this.active) return;
    if (this.renderQueued) return;
    this.renderQueued = true;
    this.raf = requestAnimationFrame(() => {
      this.renderQueued = false;
      this.raf = null;
      if (!this.reducedMotion) {
        this.start();
        return;
      }
      if (this.controls) this.controls.update();
      this.renderScene();
    });
  },

  start() {
    if (this.reducedMotion) {
      this.requestRender();
      return;
    }
    if (this.raf) return;
    const loop = () => {
      this.raf = requestAnimationFrame(loop);
      if (!this.active) return;
      if (this.reducedMotion) {
        this.raf = null;
        this.requestRender();
        return;
      }
      this.controls.update();
      this.renderScene();
    };
    this.raf = requestAnimationFrame(loop);
  },

  frameBounds(frame) {
    const bounds = (frame && frame.bounds) || { min: [-5, -5], max: [5, 5] };
    let minX = Number(bounds.min[0]);
    let minY = Number(bounds.min[1]);
    let maxX = Number(bounds.max[0]);
    let maxY = Number(bounds.max[1]);
    let minZ = 0;
    let maxZ = 0;

    ((frame && frame.nodes) || []).forEach((node) => {
      if (!node.pos) return;
      minX = Math.min(minX, Number(node.pos[0]) || 0);
      minY = Math.min(minY, Number(node.pos[1]) || 0);
      maxX = Math.max(maxX, Number(node.pos[0]) || 0);
      maxY = Math.max(maxY, Number(node.pos[1]) || 0);
      minZ = Math.min(minZ, Number(node.pos[2]) || 0);
      maxZ = Math.max(maxZ, Number(node.pos[2]) || 0);
    });

    ((frame && frame.walls) || []).forEach((wall) => {
      (wall.vertices || []).forEach((v) => {
        minX = Math.min(minX, Number(v[0]) || 0);
        minY = Math.min(minY, Number(v[1]) || 0);
        maxX = Math.max(maxX, Number(v[0]) || 0);
        maxY = Math.max(maxY, Number(v[1]) || 0);
        minZ = Math.min(minZ, Number(v[2]) || 0);
        maxZ = Math.max(maxZ, Number(v[2]) || 0);
      });
    });

    return {
      minX,
      minY,
      maxX,
      maxY,
      minZ,
      maxZ,
      cx: (minX + maxX) / 2,
      cy: (minY + maxY) / 2,
      cz: (minZ + maxZ) / 2,
      spanX: Math.max(maxX - minX, 1),
      spanY: Math.max(maxY - minY, 1),
      spanZ: Math.max(maxZ - minZ, 1),
      span: Math.max(maxX - minX, maxY - minY, 1)
    };
  },

  frameCamera(bounds) {
    const halfFovV = (this.camera.fov * Math.PI) / 360;
    const aspect = Math.max(this.camera.aspect || 1, 0.5);
    const halfFovH = Math.atan(Math.tan(halfFovV) * aspect);
    const limitingSin = Math.sin(Math.min(halfFovV, halfFovH));
    const radius = Math.hypot(bounds.spanX / 2, bounds.spanY / 2, bounds.spanZ / 2);
    const distance = Math.max((radius / limitingSin) * 1.08, bounds.span * 1.1);

    // Direction unit vector matching isometric-like angle without right-edge clipping.
    const dirLen = Math.hypot(0.55, -0.78, 0.62);
    const dx = (0.55 / dirLen) * distance;
    const dy = (-0.78 / dirLen) * distance;
    const dz = (0.62 / dirLen) * distance;

    this.controls.target.set(bounds.cx, bounds.cy, bounds.cz * 0.5);
    this.camera.position.set(bounds.cx + dx, bounds.cy + dy, bounds.cz * 0.5 + dz);
    this.controls.minDistance = bounds.span * 0.2;
    this.controls.maxDistance = bounds.span * 6;
    this.controls.update();
  },

  resetView() {
    if (!this.controls) return;
    this.userOrbited = false;
    this.frameCamera(this.frameBounds(this.frame));
    this.hasFramed = true;
    if (this.reducedMotion) this.requestRender();
  },

  syncFrame(frame) {
    if (!this.scene) return;
    const bounds = this.frameBounds(frame);
    const key = [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].join(":");
    if (key !== this.boundsKey) {
      this.boundsKey = key;
      this.syncGrid(bounds);
      this.userOrbited = false;
      this.hasFramed = false;
    }
    if (!this.hasFramed) {
      this.frameCamera(bounds);
      this.hasFramed = true;
    }
    this.syncWalls(frame.walls || []);
    this.syncPaths(frame.paths || []);
    this.syncNodes(frame.nodes || [], bounds);
    this.updateHud(frame.paths || []);
    if (this.reducedMotion) this.requestRender();
  },

  updateHud(paths) {
    if (!this.hudEl) return;
    const counts = paths.reduce((acc, p) => {
      const k = p.kind || "los";
      acc[k] = (acc[k] || 0) + 1;
      return acc;
    }, {});
    const parts = Object.entries(counts).map(([kind, count]) => `${count} ${kind}`);
    this.hudEl.textContent = parts.length ? parts.join(" · ") : "0 paths";
  },

  syncGrid(bounds) {
    const THREE = this.THREE;
    if (this.grid) {
      this.world.remove(this.grid);
      this.grid.traverse((object) => {
        if (object.geometry) this.releaseGeometry(object.geometry);
      });
      this.grid = null;
    }

    const step = gridStepFor(bounds.span);
    const minor = [];
    const major = [];
    const startX = Math.ceil(bounds.minX / step) * step;
    const startY = Math.ceil(bounds.minY / step) * step;

    for (let x = startX; x <= bounds.maxX + step * 0.001; x += step) {
      const target = Math.abs(x) < step * 0.001 ? major : minor;
      target.push(x, bounds.minY, 0, x, bounds.maxY, 0);
    }
    for (let y = startY; y <= bounds.maxY + step * 0.001; y += step) {
      const target = Math.abs(y) < step * 0.001 ? major : minor;
      target.push(bounds.minX, y, 0, bounds.maxX, y, 0);
    }

    this.grid = new THREE.Group();
    const addLines = (positions, material) => {
      if (!positions.length) return;
      const geometry = this.trackGeometry(new THREE.BufferGeometry());
      geometry.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
      this.grid.add(new THREE.LineSegments(geometry, material));
    };
    addLines(minor, this.materials.grid);
    addLines(major, this.materials.gridStrong);
    this.world.add(this.grid);
  },

  wallGeometryData(vertices) {
    const THREE = this.THREE;
    const points = vertices.map((v) => [Number(v[0]) || 0, Number(v[1]) || 0, Number(v[2]) || 0]);
    const count = points.length;
    const edges = [];
    for (let i = 0; i < count; i += 1) {
      const a = points[i];
      const b = points[(i + 1) % count];
      edges.push(a[0], a[1], a[2], b[0], b[1], b[2]);
    }

    let nx = 0;
    let ny = 0;
    let nz = 0;
    for (let i = 0; i < count; i += 1) {
      const a = points[i];
      const b = points[(i + 1) % count];
      nx += (a[1] - b[1]) * (a[2] + b[2]);
      ny += (a[2] - b[2]) * (a[0] + b[0]);
      nz += (a[0] - b[0]) * (a[1] + b[1]);
    }
    const normalLength = Math.hypot(nx, ny, nz);
    const fan = [];

    if (normalLength > 1e-9) {
      nx /= normalLength;
      ny /= normalLength;
      nz /= normalLength;

      const helper = Math.abs(nz) < 0.9 ? [0, 0, 1] : [1, 0, 0];
      let ux = helper[1] * nz - helper[2] * ny;
      let uy = helper[2] * nx - helper[0] * nz;
      let uz = helper[0] * ny - helper[1] * nx;
      const uLength = Math.hypot(ux, uy, uz) || 1;
      ux /= uLength;
      uy /= uLength;
      uz /= uLength;
      const vx = ny * uz - nz * uy;
      const vy = nz * ux - nx * uz;
      const vz = nx * uy - ny * ux;

      const contour = points.map(
        (point) =>
          new THREE.Vector2(
            point[0] * ux + point[1] * uy + point[2] * uz,
            point[0] * vx + point[1] * vy + point[2] * vz
          )
      );

      THREE.ShapeUtils.triangulateShape(contour, []).forEach(([a, b, c]) => {
        const pa = points[a];
        const pb = points[b];
        const pc = points[c];
        if (!pa || !pb || !pc) return;
        fan.push(pa[0], pa[1], pa[2], pb[0], pb[1], pb[2], pc[0], pc[1], pc[2]);
      });
    }

    if (!fan.length) {
      const centroid = [0, 0, 0];
      points.forEach((point) => {
        centroid[0] += point[0] / count;
        centroid[1] += point[1] / count;
        centroid[2] += point[2] / count;
      });
      for (let i = 0; i < count; i += 1) {
        const a = points[i];
        const b = points[(i + 1) % count];
        fan.push(centroid[0], centroid[1], centroid[2], a[0], a[1], a[2], b[0], b[1], b[2]);
      }
    }

    return { fan, edges };
  },

  syncWalls(walls) {
    const THREE = this.THREE;
    const seen = new Set();

    walls.forEach((wall) => {
      const vertices = wall.vertices || [];
      if (vertices.length < 3) return;
      seen.add(wall.id);
      const { fan, edges } = this.wallGeometryData(vertices);

      let entry = this.walls.get(wall.id);
      if (!entry) {
        entry = { mesh: null, edge: null, label: null, geometry: null, edgeGeometry: null, count: 0 };
        this.walls.set(wall.id, entry);
      }

      if (!entry.mesh || entry.count !== vertices.length) {
        this.disposeWall(entry);
        entry.geometry = this.trackGeometry(new THREE.BufferGeometry());
        entry.geometry.setAttribute("position", new THREE.Float32BufferAttribute(fan, 3));
        entry.geometry.computeVertexNormals();
        entry.mesh = new THREE.Mesh(entry.geometry, this.materials.wall);

        entry.edgeGeometry = this.trackGeometry(new THREE.BufferGeometry());
        entry.edgeGeometry.setAttribute("position", new THREE.Float32BufferAttribute(edges, 3));
        entry.edge = new THREE.LineSegments(entry.edgeGeometry, this.materials.wallEdge);

        entry.label = new this.CSS2DObject(makeLabelEl("", "wall"));
        entry.count = vertices.length;
        this.world.add(entry.mesh);
        this.world.add(entry.edge);
        this.world.add(entry.label);
      } else {
        entry.geometry.attributes.position.array.set(fan);
        entry.geometry.attributes.position.needsUpdate = true;
        entry.geometry.computeVertexNormals();
        entry.edgeGeometry.attributes.position.array.set(edges);
        entry.edgeGeometry.attributes.position.needsUpdate = true;
      }

      if (entry.label) {
        const topZ = Math.max(...vertices.map((v) => Number(v[2]) || 0));
        const cx = vertices.reduce((s, v) => s + (Number(v[0]) || 0), 0) / vertices.length;
        const cy = vertices.reduce((s, v) => s + (Number(v[1]) || 0), 0) / vertices.length;
        entry.label.position.set(cx, cy, topZ + 0.15);
        const loss = wall.loss_db ?? wall.attenuation_db;
        const lossStr = loss != null ? ` · ${loss} dB` : "";
        entry.label.element.textContent = `${wall.material || wall.id}${lossStr}`;
      }
    });

    this.walls.forEach((entry, id) => {
      if (seen.has(id)) return;
      this.disposeWall(entry);
      this.walls.delete(id);
    });
  },

  disposeWall(entry) {
    if (!entry) return;
    if (entry.mesh && this.world) this.world.remove(entry.mesh);
    if (entry.edge && this.world) this.world.remove(entry.edge);
    if (entry.label && this.world) this.world.remove(entry.label);
    this.releaseGeometry(entry.geometry);
    this.releaseGeometry(entry.edgeGeometry);
    entry.mesh = null;
    entry.edge = null;
    entry.label = null;
    entry.geometry = null;
    entry.edgeGeometry = null;
    entry.count = 0;
  },

  syncPaths(paths) {
    const THREE = this.THREE;
    const seen = new Set();
    const statTotal = paths.filter((p) => p.kind === "statistical").length;
    let statSeen = 0;

    paths.forEach((path, index) => {
      const points = path.points || [];
      if (points.length < 2) return;
      const kind =
        path.kind === "reflection" ||
        path.kind === "diffraction" ||
        path.kind === "transmission" ||
        path.kind === "statistical"
          ? path.kind
          : "los";
      const key = `${index}:${kind}`;
      seen.add(key);

      let positions;
      if (kind === "statistical" && statTotal > 1) {
        positions = buildStatisticalArc(points, statSeen, statTotal);
        statSeen += 1;
      } else {
        positions = [];
        points.forEach((p) => positions.push(Number(p[0]) || 0, Number(p[1]) || 0, Number(p[2]) || 0));
      }

      const vertexCount = positions.length / 3;
      let entry = this.paths.get(key);
      if (!entry) {
        entry = { line: null, geometry: null, count: 0, positions: null };
        this.paths.set(key, entry);
      }

      const changed =
        !entry.positions ||
        entry.positions.length !== positions.length ||
        positions.some((value, i) => value !== entry.positions[i]);

      if (!entry.line || entry.count !== vertexCount) {
        this.disposePath(entry);
        entry.geometry = this.trackGeometry(new THREE.BufferGeometry());
        entry.geometry.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
        entry.line = new THREE.Line(entry.geometry, this.materials[kind]);
        entry.count = vertexCount;
        entry.positions = positions.slice();
        this.world.add(entry.line);
        if (entry.line.material.isLineDashedMaterial) this.updateLineDistances(entry.geometry);
      } else if (changed) {
        entry.geometry.attributes.position.array.set(positions);
        entry.geometry.attributes.position.needsUpdate = true;
        entry.positions = positions.slice();
        if (entry.line.material.isLineDashedMaterial) this.updateLineDistances(entry.geometry);
      }
    });

    this.paths.forEach((entry, key) => {
      if (seen.has(key)) return;
      this.disposePath(entry);
      this.paths.delete(key);
    });
  },

  updateLineDistances(geometry) {
    const THREE = this.THREE;
    const position = geometry.attributes.position;
    if (!position) return;
    let attribute = geometry.attributes.lineDistance;
    if (!attribute || attribute.count !== position.count) {
      attribute = new THREE.BufferAttribute(new Float32Array(position.count), 1);
      geometry.setAttribute("lineDistance", attribute);
    }
    const distances = attribute.array;
    let distance = 0;
    for (let i = 0; i < position.count; i += 1) {
      if (i > 0) {
        const dx = position.getX(i) - position.getX(i - 1);
        const dy = position.getY(i) - position.getY(i - 1);
        const dz = position.getZ(i) - position.getZ(i - 1);
        distance += Math.sqrt(dx * dx + dy * dy + dz * dz);
      }
      distances[i] = distance;
    }
    attribute.needsUpdate = true;
  },

  disposePath(entry) {
    if (!entry) return;
    if (entry.line && this.world) this.world.remove(entry.line);
    this.releaseGeometry(entry.geometry);
    entry.line = null;
    entry.geometry = null;
    entry.count = 0;
    entry.positions = null;
  },

  syncNodes(nodes, bounds) {
    const THREE = this.THREE;
    const seen = new Set();
    const radius = Math.max(bounds.span * 0.018, 0.04);

    nodes.forEach((node) => {
      if (!node.pos) return;
      seen.add(node.id);
      const type = node.type === "tx" ? "tx" : "rx";

      let entry = this.nodes.get(node.id);
      if (!entry) {
        entry = { group: new THREE.Group(), sphere: null, stem: null, label: null };
        entry.sphere = new THREE.Mesh(this.sphereGeometry, this.materials[type]);
        entry.stem = new THREE.Mesh(this.stemGeometry, this.materials[type]);
        entry.stem.rotation.x = Math.PI / 2;
        entry.label = new this.CSS2DObject(makeLabelEl("", type));
        entry.group.add(entry.sphere);
        entry.group.add(entry.stem);
        entry.group.add(entry.label);
        this.nodes.set(node.id, entry);
        this.world.add(entry.group);
      }

      entry.sphere.material = this.materials[type];
      entry.stem.material = this.materials[type];
      const x = Number(node.pos[0]) || 0;
      const y = Number(node.pos[1]) || 0;
      const z = Number(node.pos[2]) || 0;
      entry.sphere.position.set(x, y, z);
      entry.sphere.scale.setScalar(radius);

      entry.label.position.set(x, y, z + radius + 0.25);
      entry.label.element.className = `scene-3d-label is-${type}`;
      entry.label.element.textContent = `${node.id} · z ${formatNumber(z)}m`;

      const length = Math.abs(z);
      entry.stem.visible = length > radius * 0.5;
      if (entry.stem.visible) {
        entry.stem.position.set(x, y, z / 2);
        entry.stem.scale.set(radius * 0.35, length, radius * 0.35);
      }
    });

    this.nodes.forEach((entry, id) => {
      if (seen.has(id)) return;
      this.world.remove(entry.group);
      this.nodes.delete(id);
    });
  },

  destroyed() {
    this.wanted = null;
    this.active = false;
    if (this.raf) cancelAnimationFrame(this.raf);
    this.raf = null;
    this.renderQueued = false;
    if (this.motionQuery && this.onMotionChange) {
      if (this.motionQuery.removeEventListener) {
        this.motionQuery.removeEventListener("change", this.onMotionChange);
      } else if (this.motionQuery.removeListener) {
        this.motionQuery.removeListener(this.onMotionChange);
      }
    }
    this.motionQuery = null;
    this.onMotionChange = null;
    if (this.observer) this.observer.disconnect();
    this.observer = null;
    if (this.controls && this.onControlsStart) {
      this.controls.removeEventListener("start", this.onControlsStart);
    }
    if (this.controls && this.onControlsChange) {
      this.controls.removeEventListener("change", this.onControlsChange);
    }
    if (this.resetButton && this.onResetView) {
      this.resetButton.removeEventListener("click", this.onResetView);
    }
    if (this.controls) this.controls.dispose();
    if (this.viewHelper) this.viewHelper.dispose();
    this.viewHelper = null;
    this.walls.forEach((entry) => this.disposeWall(entry));
    this.walls.clear();
    this.paths.forEach((entry) => this.disposePath(entry));
    this.paths.clear();
    this.nodes.forEach((entry) => {
      if (this.world) this.world.remove(entry.group);
    });
    this.nodes.clear();
    if (this.labelRenderer && this.labelRenderer.domElement.parentNode) {
      this.labelRenderer.domElement.parentNode.removeChild(this.labelRenderer.domElement);
    }
    this.labelRenderer = null;
    this.geometries.forEach((geometry) => geometry.dispose());
    this.geometries.clear();
    Object.values(this.materials).forEach((material) => material.dispose());
    this.materials = {};
    if (this.renderer) {
      this.renderer.dispose();
      this.renderer.forceContextLoss();
      const canvas = this.renderer.domElement;
      if (canvas && canvas.parentNode) canvas.parentNode.removeChild(canvas);
      this.renderer = null;
    }
    this.grid = null;
    this.scene = null;
    this.camera = null;
    this.controls = null;
    this.world = null;
    this.frame = null;
  }
};

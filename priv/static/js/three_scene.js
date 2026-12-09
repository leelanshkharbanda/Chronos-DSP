"use strict";

import { clamp, formatNumber } from "./shared.js";

// three.js palette, generated from scripts/tokens.json by `mix tokens`.
// <generated: tokens>
const SCENE3D_COLORS = {
  background: 0x0b0c0e,
  grid: 0x23252a,
  gridStrong: 0x636770,
  wall: 0x8a8f98,
  wallEdge: 0xd0d3da,
  tx: 0x5e9eff,
  rx: 0xf59e0b,
  los: 0x5e9eff,
  reflection: 0xf59e0b,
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

function normalizePathKind(kind) {
  return kind === "reflection" || kind === "diffraction" || kind === "transmission" || kind === "statistical"
    ? kind
    : "los";
}

function firstFiniteField(path, keys) {
  if (!path) return null;
  for (const key of keys) {
    const v = path[key];
    if (v != null && Number.isFinite(Number(v))) return Number(v);
  }
  return null;
}

function pathGainDb(path) {
  const db = firstFiniteField(path, ["gain_db", "gainDb", "gain_dB", "path_gain_db", "power_db", "powerDb", "gain_dbm"]);
  if (db != null) return db;
  if (path && path.gain != null && Number.isFinite(Number(path.gain))) {
    return 20 * Math.log10(Math.max(Math.abs(Number(path.gain)), 1e-12));
  }
  return null;
}

function pathDelayNs(path) {
  if (path && path.delay_s != null && Number.isFinite(Number(path.delay_s))) {
    return Number(path.delay_s) * 1e9;
  }
  const keys = ["excess_delay_ns", "excessDelayNs", "delay_ns", "delayNs", "tau_ns", "excess_delay", "delay"];
  if (!path) return null;
  for (const key of keys) {
    const v = path[key];
    if (v != null && Number.isFinite(Number(v))) {
      const n = Number(v);
      if (key.includes("ns") || key.includes("Ns")) return n;
      return Math.abs(n) < 0.01 && n !== 0 ? n * 1e9 : n;
    }
  }
  return null;
}

function pathDopplerHz(path) {
  return firstFiniteField(path, ["doppler_hz", "dopplerHz", "doppler_shift_hz", "doppler", "fd_hz", "frequency_shift_hz"]);
}

function rampColorHex(THREE, stops, t) {
  const clamped = clamp(t, 0, 1);
  const color = new THREE.Color(stops[0][1]);
  for (let i = 1; i < stops.length; i += 1) {
    const [pos, hex] = stops[i];
    const prevPos = stops[i - 1][0];
    if (clamped <= pos) {
      const span = Math.max(pos - prevPos, 1e-9);
      const local = clamp((clamped - prevPos) / span, 0, 1);
      color.lerpColors(new THREE.Color(stops[i - 1][1]), new THREE.Color(hex), local);
      return color.getHex();
    }
  }
  return stops[stops.length - 1][1];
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

// Default perspective framing: sleek ~32deg elevation, looking across the
// corner walls toward RX (azimuth -55deg from +X, matching the old view dir
// azimuth but at the tighter specified elevation).
const DEFAULT_CAMERA_ELEVATION_DEG = 32;
const DEFAULT_CAMERA_AZIMUTH_DEG = -55;
function defaultCameraDirection(THREE) {
  const elevation = (DEFAULT_CAMERA_ELEVATION_DEG * Math.PI) / 180;
  const azimuth = (DEFAULT_CAMERA_AZIMUTH_DEG * Math.PI) / 180;
  return new THREE.Vector3(
    Math.cos(elevation) * Math.cos(azimuth),
    Math.cos(elevation) * Math.sin(azimuth),
    Math.sin(elevation)
  ).normalize();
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
    this.selectedNodeId = null;
    this.nodeOrder = [];
    this.dragState = null;
    this.firstRunCueDismissed = false;
    this.hoveredPathKey = null;
    this.pathReadoutEl = null;
    this.hoverReadoutEl = null;
    this.hoverCardEl = null;
    this.hoverCardRows = null;
    this.hoverCardKey = null;
    this.pathHitMeshes = [];
    this.wallMeshes = [];
    this.wallDownValid = false;
    this.wallDownClientX = 0;
    this.wallDownClientY = 0;
    this.wallDownPointerId = null;
    this.onCanvasPointerLeave = null;
    this.heatWallSegs = null;
    this.heatTxFlat = null;
    this.heatLam = 0;
    this.heatTxPower = 0;
    this.heatTxGain = 0;
    this.heatRxGain = 0;
    this.heatCableLoss = 0;
    this.zHandle = null;
    this.zStem = null;
    this.raycaster = null;
    this.materials = {};
    this.geometries = new Set();
    this.note = this.el.querySelector(".scene-3d-note");
    this.hint = this.el.querySelector(".scene-3d-hint");
    this.hudEl = this.el.querySelector(".scene-3d-hud");
    this.loadingEl = this.el.querySelector(".scene-3d-loading");
    this.resetButton = this.el.querySelector(".scene-3d-reset");
    this.colorBy = "kind";
    this.dynamicRangeDb = -40;
    this.cameraTween = null;
    this.craftControlsEl = null;
    this.colorBySelect = null;
    this.dynamicRangeInput = null;
    this.dynamicRangeValueEl = null;
    this.currentBounds = null;
    this.visiblePathCount = null;
    this.totalPathCount = 0;
    this.heatmapOn = true;
    this.pulsesOn = true;
    this.heatmapDirty = true;
    this.heatmapHash = "";
    this.heatmapTexture = null;
    this.heatmapData = null;
    this.heatmapMesh = null;
    this.heatmapLegendEl = null;
    this.heatmapLegendCanvas = null;
    this.heatmapPeakEl = null;
    this.heatmapFloorEl = null;
    this.heatmapLut = null;
    this.pulseGroup = null;
    this.pulseMesh = null;
    this.pulseClock = 0;
    this.pulseLastNow = 0;
    this.txRings = [];
    this.heatProbeEl = null;
    this.wallDownPendingId = null;
    this.heatPlane = null;
    this.heatHitPoint = null;
    this.heatButton = null;
    this.pulsesButton = null;
    this.onChronosCamera = null;
    this.onChronosLayer = null;
    this.onChronosPdpHover = null;
    this.el.tabIndex = 0;
    this.el.setAttribute("tabindex", "0");
    this.el.setAttribute("role", "application");
    this.el.setAttribute("aria-label", "Interactive 3D propagation stage");
    this.onStageKeyDown = (event) => this.handleStageKeyDown(event);
    this.el.addEventListener("keydown", this.onStageKeyDown);
    this.onChronosCamera = (event) => this.handleChronosCamera(event);
    this.onChronosLayer = (event) => this.handleChronosLayer(event);
    this.onChronosPdpHover = (event) => this.handleChronosPdpHover(event);
    this.el.addEventListener("chronos:camera", this.onChronosCamera);
    this.el.addEventListener("chronos:layer", this.onChronosLayer);
    window.addEventListener("chronos:pdp-hover", this.onChronosPdpHover);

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
    if (!THREE) return;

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
    this.controls.minPolarAngle = 0; // top-down preset uses a 0.001 rad polar epsilon
    this.controls.maxPolarAngle = Math.PI / 2 - 0.02;

    this.viewHelper = new this.ViewHelper(this.camera, this.renderer.domElement);
    this.viewHelper.setLabels("X", "Y", "Z");
    this.viewHelper.location = { top: null, bottom: 26, right: 6, left: null };

    this.onControlsStart = () => {
      this.cancelCameraTween();
      this.userOrbited = true;
      if (this.hint) this.hint.classList.add("is-faded");
    };
    this.controls.addEventListener("start", this.onControlsStart);
    this.onControlsChange = () => this.requestRender();
    this.controls.addEventListener("change", this.onControlsChange);
    this.onResetView = () => this.resetView();
    if (this.resetButton) this.resetButton.addEventListener("click", this.onResetView);
    this.renderer.domElement.tabIndex = 0;
    this.raycaster = new THREE.Raycaster();
    this.onCanvasPointerDown = (event) => this.handleCanvasPointerDown(event);
    this.onCanvasPointerMove = (event) => this.handleCanvasPointerMove(event);
    this.onCanvasPointerUp = (event) => this.handleCanvasPointerUp(event);
    this.onCanvasPointerCancel = (event) => this.handleCanvasPointerCancel(event);
    this.onCanvasPointerLeave = (event) => this.handleCanvasPointerLeave(event);
    this.onCanvasWheel = () => this.cancelCameraTween();
    this.renderer.domElement.addEventListener("pointerdown", this.onCanvasPointerDown);
    this.renderer.domElement.addEventListener("pointermove", this.onCanvasPointerMove);
    this.renderer.domElement.addEventListener("pointerup", this.onCanvasPointerUp);
    this.renderer.domElement.addEventListener("pointercancel", this.onCanvasPointerCancel);
    this.renderer.domElement.addEventListener("pointerleave", this.onCanvasPointerLeave);
    this.renderer.domElement.addEventListener("wheel", this.onCanvasWheel, { passive: true });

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
      opacity: 0.24,
      depthWrite: false,
      side: THREE.DoubleSide,
      roughness: 0.8,
      metalness: 0.1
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
    this.ringGeometry = this.trackGeometry(new THREE.RingGeometry(0.85, 1, 48));
    this.stemGeometry = this.trackGeometry(new THREE.CylinderGeometry(0.5, 0.5, 1, 8));
    this.glyphGeometries = {
      reflection: this.trackGeometry(new THREE.OctahedronGeometry(1)),
      diffraction: this.trackGeometry(new THREE.TetrahedronGeometry(1)),
      transmission: this.trackGeometry(new THREE.BoxGeometry(1.4, 1.4, 1.4))
    };
    this.glyphMaterials = {
      reflection: new THREE.MeshStandardMaterial({ color: SCENE3D_COLORS.reflection, emissive: SCENE3D_COLORS.reflection, emissiveIntensity: 0.45, roughness: 0.35 }),
      diffraction: new THREE.MeshStandardMaterial({ color: SCENE3D_COLORS.diffraction, emissive: SCENE3D_COLORS.diffraction, emissiveIntensity: 0.45, roughness: 0.35 }),
      transmission: new THREE.MeshStandardMaterial({ color: SCENE3D_COLORS.transmission, emissive: SCENE3D_COLORS.transmission, emissiveIntensity: 0.45, roughness: 0.35 })
    };
    this.materials["glyph-reflection"] = this.glyphMaterials.reflection;
    this.materials["glyph-diffraction"] = this.glyphMaterials.diffraction;
    this.materials["glyph-transmission"] = this.glyphMaterials.transmission;

    this.materials.zHandle = new THREE.MeshStandardMaterial({
      color: SCENE3D_COLORS.tx,
      emissive: SCENE3D_COLORS.tx,
      emissiveIntensity: 0.9,
      roughness: 0.3
    });
    this.zHandle = new THREE.Mesh(this.trackGeometry(new THREE.OctahedronGeometry(0.35)), this.materials.zHandle);
    this.zHandle.name = "zHandle";
    this.zHandle.userData = { kind: "z-handle", handle: "z" };
    this.zHandle.visible = false;
    this.world.add(this.zHandle);
    this.zStem = new THREE.Mesh(this.trackGeometry(new THREE.CylinderGeometry(0.03, 0.03, 1, 8)), this.materials.zHandle);
    this.zStem.rotation.x = Math.PI / 2;
    this.zStem.visible = false;
    this.world.add(this.zStem);
    this.buildPathReadout();
    this.buildHoverCard();
    this.buildHeatmap();
    this.buildPulses();

    this.buildCraftControls();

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
    this.resolveLabelOverlaps();
  },

  // Screen-space label repulsion: CSS2DRenderer stamps each label at its
  // projected position, so labels at a wall corner (brick/concrete/tx1/rx1)
  // can stack. Project every label with the camera, sort by screen Y, and
  // push any label within 110px horizontally and 26px vertically of an
  // already-placed one down via a CSS translateY offset (applied after the
  // label render, and stripped/recomputed idempotently on each pass).
  resolveLabelOverlaps() {
    if (!this.camera || !this.THREE) return;
    const labels = [];
    const pushLabel = (label) => {
      if (label && label.element) labels.push(label);
    };
    if (this.nodes) this.nodes.forEach((entry) => pushLabel(entry.label));
    if (this.walls) this.walls.forEach((entry) => pushLabel(entry.label));
    if (!labels.length) return;
    if (this.camera.updateMatrixWorld) this.camera.updateMatrixWorld();
    const clientWidth = this.el && this.el.clientWidth ? this.el.clientWidth : 0;
    const clientHeight = this.el && this.el.clientHeight ? this.el.clientHeight : 0;
    const width = Math.max(this.width || 0, clientWidth, 1);
    const height = Math.max(this.height || 0, clientHeight, 1);
    const vector = new this.THREE.Vector3();
    const projected = [];
    labels.forEach((label) => {
      if (label.getWorldPosition) label.getWorldPosition(vector);
      else if (label.position) vector.copy(label.position);
      else return;
      vector.project(this.camera);
      if (!Number.isFinite(vector.x) || !Number.isFinite(vector.y) || !Number.isFinite(vector.z)) return;
      if (vector.z > 1 || vector.z < -1) return;
      projected.push({
        element: label.element,
        x: (vector.x * 0.5 + 0.5) * width,
        y: (-vector.y * 0.5 + 0.5) * height,
        offset: 0
      });
    });
    projected.sort((a, b) => a.y - b.y);
    const placed = [];
    projected.forEach((item) => {
      let conflict = true;
      let guard = 0;
      while (conflict && guard < 10) {
        conflict = false;
        guard += 1;
        for (const other of placed) {
          const otherY = other.y + other.offset;
          if (Math.abs(item.x - other.x) < 110 && Math.abs(item.y + item.offset - otherY) < 26) {
            item.offset = otherY + 26 - item.y;
            conflict = true;
          }
        }
      }
      placed.push(item);
    });
    placed.forEach((item) => {
      if (!item.element || !item.element.style) return;
      const current = item.element.style.transform
        ? String(item.element.style.transform).replace(/ translateY\([^)]*\)$/, "")
        : "";
      item.element.style.transform = item.offset ? `${current} translateY(${item.offset.toFixed(1)}px)` : current;
    });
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
      this.updateCameraTween();
      if (this.controls) this.controls.update();
      this.updateHeatmapIfDirty();
      this.updatePulses();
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
      this.updateCameraTween();
      this.controls.update();
      this.updateHeatmapIfDirty();
      this.updatePulses();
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

  computeBoundsSphere(bounds) {
    const THREE = this.THREE;
    if (!THREE) return null;
    const center = new THREE.Vector3(bounds.cx, bounds.cy, bounds.cz * 0.5);
    const radius = Math.max(Math.hypot(bounds.spanX / 2, bounds.spanY / 2, bounds.spanZ / 2), bounds.span * 0.5, 0.5);
    return new THREE.Sphere(center, radius);
  },

  computeWorldSphere() {
    if (!this.world || !this.THREE) return null;
    const THREE = this.THREE;
    const excluded = new Set([this.grid, this.heatmapMesh, this.pulseGroup].filter(Boolean));
    const isExcluded = (obj) => {
      let node = obj;
      while (node) {
        if (excluded.has(node)) return true;
        node = node.parent;
      }
      return false;
    };
    this.world.updateMatrixWorld(true);
    const box = new THREE.Box3().makeEmpty();
    const tmpBox = new THREE.Box3();
    const stack = [...(this.world.children || [])];
    while (stack.length > 0) {
      const obj = stack.pop();
      if (isExcluded(obj)) continue;
      if (obj.geometry) {
        if (obj.boundingBox !== undefined) {
          if (!obj.boundingBox && obj.computeBoundingBox) obj.computeBoundingBox();
          if (obj.boundingBox) tmpBox.copy(obj.boundingBox).applyMatrix4(obj.matrixWorld);
          else tmpBox.makeEmpty();
        } else {
          if (!obj.geometry.boundingBox) obj.geometry.computeBoundingBox();
          if (obj.geometry.boundingBox) tmpBox.copy(obj.geometry.boundingBox).applyMatrix4(obj.matrixWorld);
          else tmpBox.makeEmpty();
        }
        if (!tmpBox.isEmpty()) box.union(tmpBox);
      }
      const children = obj.children || [];
      for (let i = children.length - 1; i >= 0; i -= 1) stack.push(children[i]);
    }
    if (box.isEmpty()) return null;
    const sphere = box.getBoundingSphere(new THREE.Sphere());
    if (!sphere || !Number.isFinite(sphere.radius) || sphere.radius <= 0) return null;
    return sphere;
  },

  fitDistanceForSphere(sphere) {
    const halfFovV = (this.camera.fov * Math.PI) / 360;
    const aspect = Math.max(this.camera.aspect || 1, 0.5);
    const halfFovH = Math.atan(Math.tan(halfFovV) * aspect);
    const limitingSin = Math.sin(Math.min(halfFovV, halfFovH));
    return Math.max((sphere.radius / limitingSin) * 1.12, sphere.radius * 1.12);
  },

  applyCameraPlacement(center, direction, distance, animate) {
    const dir = direction.clone().normalize();
    const position = center.clone().add(dir.multiplyScalar(distance));
    this.controls.minDistance = Math.max(distance * 0.06, 0.1);
    this.controls.maxDistance = distance * 8;
    this.tweenCameraTo(position, center.clone(), animate);
  },

  frameCamera(bounds) {
    if (!this.controls || !this.camera) return;
    this.currentBounds = bounds;
    const sphere = this.computeWorldSphere() || this.computeBoundsSphere(bounds);
    const distance = this.fitDistanceForSphere(sphere);
    const dir = defaultCameraDirection(this.THREE);
    this.applyCameraPlacement(sphere.center.clone(), dir, distance, false);
  },

  fitView() {
    if (!this.controls || !this.camera) return;
    const bounds = this.frameBounds(this.frame);
    this.currentBounds = bounds;
    const sphere = this.computeWorldSphere() || this.computeBoundsSphere(bounds);
    const distance = this.fitDistanceForSphere(sphere);
    const currentDir = this.camera.position.clone().sub(this.controls.target);
    const dir = currentDir.lengthSq() > 1e-9 ? currentDir.normalize() : defaultCameraDirection(this.THREE);
    this.userOrbited = false;
    this.applyCameraPlacement(sphere.center.clone(), dir, distance, true);
    this.hasFramed = true;
    if (this.reducedMotion) this.requestRender();
  },

  setViewPreset(preset) {
    if (!this.controls || !this.camera) return;
    if (preset === "fit" || preset === "f" || preset === "F") {
      this.fitView();
      return;
    }
    const bounds = this.frameBounds(this.frame);
    this.currentBounds = bounds;
    const sphere = this.computeWorldSphere() || this.computeBoundsSphere(bounds);
    const distance = this.fitDistanceForSphere(sphere);
    let dir;
    if (preset === "top" || preset === "top_down" || preset === "top-down" || preset === "2") {
      const polarEpsilon = 0.001;
      dir = new this.THREE.Vector3(0, -Math.sin(polarEpsilon), Math.cos(polarEpsilon));
    } else if (preset === "isometric" || preset === "iso" || preset === "3") {
      dir = new this.THREE.Vector3(1, -1, 1).normalize();
    } else {
      dir = defaultCameraDirection(this.THREE);
    }
    this.userOrbited = true;
    this.applyCameraPlacement(sphere.center.clone(), dir, distance, true);
    if (this.reducedMotion) this.requestRender();
  },

  resetView() {
    this.fitView();
  },

  tweenCameraTo(position, target, animate) {
    if (!this.camera || !this.controls) return;
    this.cancelCameraTween();
    if (!animate || this.reducedMotion) {
      this.camera.position.copy(position);
      this.controls.target.copy(target);
      this.controls.update();
      return;
    }
    this.cameraTween = {
      startedAt: performance.now(),
      duration: 600,
      fromPosition: this.camera.position.clone(),
      toPosition: position.clone(),
      fromTarget: this.controls.target.clone(),
      toTarget: target.clone()
    };
    this.controls.enabled = false;
    if (this.active) this.start();
  },

  updateCameraTween() {
    if (!this.cameraTween || !this.camera || !this.controls) return false;
    const tween = this.cameraTween;
    const t = clamp((performance.now() - tween.startedAt) / tween.duration, 0, 1);
    const eased = t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
    this.camera.position.lerpVectors(tween.fromPosition, tween.toPosition, eased);
    this.controls.target.lerpVectors(tween.fromTarget, tween.toTarget, eased);
    if (t >= 1) {
      this.cameraTween = null;
      this.controls.enabled = true;
    } else {
      this.camera.lookAt(this.controls.target);
    }
    return true;
  },

  cancelCameraTween() {
    if (this.cameraTween) {
      this.cameraTween = null;
      if (this.controls) this.controls.enabled = true;
    }
  },


  dismissFirstRunCue() {
    if (this.firstRunCueDismissed) return;
    this.firstRunCueDismissed = true;
    this.pushEvent("dismiss_first_run_cue", {});
  },

  currentNodeData(id) {
    const entry = id != null ? this.nodes.get(id) : null;
    if (entry && entry.pos) return { id, pos: entry.pos.slice(), entry };
    const frameNode = ((this.frame && this.frame.nodes) || []).find((n) => String(n.id) === String(id));
    if (frameNode && frameNode.pos) {
      return {
        id: frameNode.id,
        pos: [Number(frameNode.pos[0]) || 0, Number(frameNode.pos[1]) || 0, Number(frameNode.pos[2]) || 0],
        entry: null
      };
    }
    return null;
  },

  selectNode(id) {
    this.selectedNodeId = id != null ? id : null;
    this.updateZHandle();
    if (this.reducedMotion) this.requestRender();
  },

  updateZHandle() {
    if (!this.zHandle) return;
    const entry = this.selectedNodeId != null ? this.nodes.get(this.selectedNodeId) : null;
    if (!entry || !entry.pos) {
      this.zHandle.visible = false;
      if (this.zStem) this.zStem.visible = false;
      return;
    }
    const x = entry.pos[0];
    const y = entry.pos[1];
    const z = entry.pos[2];
    const radius = entry.radius || 0.2;
    const offset = Math.max(1.0, radius * 6);
    this.zHandle.position.set(x, y, z + offset);
    this.zHandle.scale.setScalar(clamp(radius * 5, 1, 2.5));
    this.zHandle.userData.nodeId = this.selectedNodeId;
    this.zHandle.userData.id = this.selectedNodeId;
    this.zHandle.visible = true;
    if (this.zStem) {
      this.zStem.position.set(x, y, z + offset / 2);
      this.zStem.scale.set(1, offset, 1);
      this.zStem.userData.nodeId = this.selectedNodeId;
      this.zStem.userData.id = this.selectedNodeId;
      this.zStem.visible = true;
    }
  },

  moveNodeVisual(id, x, y, z) {
    const entry = this.nodes.get(id);
    if (!entry) return;
    entry.pos = [x, y, z];
    const radius = entry.radius || 0.2;
    if (entry.sphere) entry.sphere.position.set(x, y, z);
    if (entry.ring) entry.ring.position.set(x, y, 0.01);
    if (entry.label) entry.label.position.set(x, y, z + radius + 0.25);
    if (entry.stem) {
      const length = Math.abs(z);
      entry.stem.visible = length > radius * 0.5;
      if (entry.stem.visible) {
        entry.stem.position.set(x, y, z / 2);
        entry.stem.scale.set(radius * 0.35, length, radius * 0.35);
      }
    }
    this.updateZHandle();
  },

  buildPathReadout() {
    if (this.pathReadoutEl || !this.el) return;
    const el = document.createElement("div");
    el.className = "scene-3d-path-readout";
    el.style.cssText =
      "position:absolute;left:50%;bottom:12px;transform:translateX(-50%);z-index:7;display:none;padding:4px 10px;border-radius:999px;border:1px solid var(--border-ui);background:var(--surface-overlay);color:var(--text-primary);font:11px system-ui,sans-serif;pointer-events:none;white-space:nowrap;";
    el.hidden = true;
    this.pathReadoutEl = el;
    this.el.appendChild(el);
  },

  buildHoverCard() {
    if (this.hoverCardEl || !this.el) return;
    const card = document.createElement("div");
    card.className = "scene-3d-hover-card";
    card.style.cssText =
      "position:absolute;z-index:9;padding:8px 10px;border-radius:8px;border:1px solid var(--border-ui);background:var(--surface-overlay);color:var(--text-primary);font:11px system-ui,sans-serif;pointer-events:none;min-width:132px;white-space:nowrap;";
    card.hidden = true;
    const rows = {};
    const defs = [
      ["kind", "Path"],
      ["gain", "Gain"],
      ["excess", "Excess Delay"],
      ["doppler", "Doppler"],
      ["bounces", "Bounces"]
    ];
    defs.forEach(([name, label]) => {
      const row = document.createElement("div");
      row.style.cssText = "display:flex;justify-content:space-between;gap:14px;line-height:1.55;font-size:11px;";
      const keyEl = document.createElement("span");
      keyEl.style.cssText = "opacity:0.7;";
      keyEl.textContent = label;
      const valEl = document.createElement("span");
      valEl.textContent = "";
      row.appendChild(keyEl);
      row.appendChild(valEl);
      card.appendChild(row);
      rows[name] = valEl;
    });
    this.hoverCardEl = card;
    this.hoverCardRows = rows;
    this.el.appendChild(card);
  },

  hideHoverCard() {
    if (this.hoverCardEl) this.hoverCardEl.hidden = true;
    this.hoverCardKey = null;
  },

  positionHoverCard(event) {
    if (!this.hoverCardEl || !event || !this.el) return;
    const rect = this.el.getBoundingClientRect();
    if (!rect.width || !rect.height) return;
    const x = event.clientX - rect.left;
    const y = event.clientY - rect.top;
    const w = this.hoverCardEl.offsetWidth || 132;
    const h = this.hoverCardEl.offsetHeight || 110;
    const left = Math.max(10, Math.min(rect.width - w - 10, x + 14));
    const top = Math.max(10, Math.min(rect.height - h - 10, y + 14));
    this.hoverCardEl.style.left = left + "px";
    this.hoverCardEl.style.top = top + "px";
  },

  showHoverCard(key, path, event) {
    if (!this.hoverCardEl || !this.hoverCardRows || !key || !path) return;
    this.buildHoverCard();
    const rows = this.hoverCardRows;
    if (!rows) return;
    const kind = normalizePathKind(path.kind);
    const label =
      kind === "los"
        ? "LOS"
        : kind === "reflection"
          ? "Reflection"
          : kind === "diffraction"
            ? "Diffraction"
            : kind === "statistical"
              ? "Statistical"
              : kind;
    const bouncesValue = firstFiniteField(path, ["bounces", "bounce_count", "num_bounces", "reflection_count", "bounceCount"]);
    const bounces = bouncesValue != null ? Math.round(bouncesValue) : Math.max(((path && path.points) || []).length - 2, 0);
    const delay = pathDelayNs(path);
    const gain = pathGainDb(path);
    const doppler = pathDopplerHz(path);
    let minDelay = null;
    const framePaths = (this.frame && this.frame.paths) || [];
    for (let i = 0; i < framePaths.length; i += 1) {
      const d = pathDelayNs(framePaths[i]);
      if (d != null && Number.isFinite(d) && (minDelay == null || d < minDelay)) minDelay = d;
    }
    const excess = delay != null && minDelay != null ? delay - minDelay : delay;
    const fmt = (v, unit) => (v == null || !Number.isFinite(Number(v)) ? "—" : formatNumber(v) + unit);
    rows.kind.textContent = label;
    rows.gain.textContent = fmt(gain, " dB");
    rows.excess.textContent = fmt(excess, " ns");
    rows.doppler.textContent = fmt(doppler, " Hz");
    rows.bounces.textContent = String(bounces);
    this.hoverCardKey = key;
    this.hoverCardEl.hidden = false;
    if (event) this.positionHoverCard(event);
  },

  pathReadoutText(path) {
    const kind = normalizePathKind(path && path.kind);
    const bouncesValue = firstFiniteField(path, ["bounces", "bounce_count", "num_bounces", "reflection_count", "bounceCount"]);
    const bounces =
      bouncesValue != null ? Math.round(bouncesValue) : Math.max(((path && path.points) || []).length - 2, 0);
    const delay = pathDelayNs(path);
    const gain = pathGainDb(path);
    const doppler = pathDopplerHz(path);
    const fmt = (v) => (v == null ? "—" : formatNumber(v));
    return `${kind} \u00b7 ${bounces} bounces \u00b7 ${fmt(delay)} ns \u00b7 ${fmt(gain)} dB \u00b7 ${fmt(doppler)} Hz`;
  },

  setHoveredPath(key, path, opts) {
    this.hoveredPathKey = key || null;
    const fromExternal = opts && opts.fromExternal === true;
    if (!fromExternal && typeof window !== "undefined") {
      try {
        window.dispatchEvent(
          new CustomEvent("chronos:path-hover", {
            detail: {
              key: key || null,
              index: key ? parseInt(String(key).split(":")[0], 10) : null,
              path: path || null
            }
          })
        );
      } catch (_error) {}
    }
    this.paths.forEach((entry, k) => {
      if (!entry.material) return;
      const base = entry.baseOpacity != null ? entry.baseOpacity : entry.material.opacity;
      entry.material.opacity = !key ? base : k === key ? 1 : 0.22;
      if (entry.material.emissiveIntensity !== undefined) {
        entry.material.emissiveIntensity = key && k === key ? 0.85 : 0.38;
      }
    });
    if (this.pathReadoutEl) {
      if (key && path) {
        this.pathReadoutEl.textContent = this.pathReadoutText(path);
        this.pathReadoutEl.style.display = "";
        this.pathReadoutEl.hidden = false;
      } else {
        this.pathReadoutEl.style.display = "none";
        this.pathReadoutEl.hidden = true;
      }
    }
    if (!key || !path) this.hideHoverCard();
    if (this.reducedMotion) this.requestRender();
  },

  reconcileHoveredPath() {
    if (!this.hoveredPathKey) return;
    const entry = this.paths.get(this.hoveredPathKey);
    if (!entry || !entry.visible || entry.visible === false) {
      this.setHoveredPath(null, null);
      return;
    }
    const path = entry.pathData || entry.path || null;
    if (!path) {
      this.setHoveredPath(null, null);
      return;
    }
    this.setHoveredPath(this.hoveredPathKey, path);
    if (this.hoverCardEl && !this.hoverCardEl.hidden && this.hoverCardKey === this.hoveredPathKey) {
      this.showHoverCard(this.hoveredPathKey, path, null);
    }
  },

  pointerToNDC(event) {
    if (!this.renderer || !this.renderer.domElement) return null;
    const rect = this.renderer.domElement.getBoundingClientRect();
    if (!rect.width || !rect.height) return null;
    return {
      x: ((event.clientX - rect.left) / rect.width) * 2 - 1,
      y: -(((event.clientY - rect.top) / rect.height) * 2 - 1)
    };
  },

  castRay(event) {
    if (!this.raycaster || !this.camera) return null;
    const ndc = this.pointerToNDC(event);
    if (!ndc) return null;
    this.raycaster.setFromCamera(new this.THREE.Vector2(ndc.x, ndc.y), this.camera);
    return this.raycaster;
  },

  handleCanvasPointerDown(event) {
    this.wallDownValid = false;
    this.wallDownPointerId = event.pointerId != null ? event.pointerId : null;
    this.wallDownClientX = event.clientX || 0;
    this.wallDownClientY = event.clientY || 0;
    this.cancelCameraTween();
    if (this.renderer && this.renderer.domElement) {
      try {
        this.renderer.domElement.focus();
      } catch (_error) {}
      if (event.pointerId != null && this.renderer.domElement.setPointerCapture) {
        try {
          this.renderer.domElement.setPointerCapture(event.pointerId);
        } catch (_error) {}
      }
    }
    this.dismissFirstRunCue();
    if (!this.active || !this.camera || !this.scene) return;
    if (event.button != null && event.button !== 0) return;
    const raycaster = this.castRay(event);
    if (!raycaster) return;
    const handleTargets = [];
    if (this.zHandle && this.zHandle.visible) handleTargets.push(this.zHandle);
    if (this.zStem && this.zStem.visible) handleTargets.push(this.zStem);
    if (handleTargets.length && raycaster.intersectObjects(handleTargets, false).length && this.selectedNodeId != null) {
      const data = this.currentNodeData(this.selectedNodeId);
      if (!data) return;
      const nx = data.pos[0];
      const ny = data.pos[1];
      const nz = data.pos[2];
      const normal = new this.THREE.Vector3(this.camera.position.x - nx, this.camera.position.y - ny, 0);
      if (normal.lengthSq() < 1e-9) normal.set(0, -1, 0);
      normal.normalize();
      const plane = new this.THREE.Plane().setFromNormalAndCoplanarPoint(
        normal,
        new this.THREE.Vector3(nx, ny, nz)
      );
      const hitPoint = new this.THREE.Vector3(nx, ny, nz);
      raycaster.ray.intersectPlane(plane, hitPoint);
      this.dragState = {
        kind: "z",
        id: this.selectedNodeId,
        pointerId: event.pointerId,
        startClientX: event.clientX,
        startClientY: event.clientY,
        moved: false,
        active: true,
        plane,
        offsetZ: hitPoint.z - nz,
        startPos: data.pos.slice(),
        currentPos: data.pos.slice()
      };
      if (this.controls) this.controls.enabled = false;
      event.preventDefault();
      return;
    }
    const spheres = [];
    this.nodes.forEach((entry) => {
      if (entry.sphere) spheres.push(entry.sphere);
    });
    const hits = spheres.length ? raycaster.intersectObjects(spheres, false) : [];
    if (!hits.length) {
      if (event.button == null || event.button === 0) {
        const wallHits = this.wallMeshes && this.wallMeshes.length ? raycaster.intersectObjects(this.wallMeshes, false) : [];
        if (wallHits.length) {
          const wallId = wallHits[0].object.userData.wallId;
          if (wallId != null) {
            this.wallDownValid = true;
            this.wallDownPendingId = wallId;
          }
        } else {
          this.wallDownPendingId = null;
        }
      }
      return;
    }
    const hitObject = hits[0].object;
    const id = hitObject.userData.nodeId != null ? hitObject.userData.nodeId : hitObject.userData.id;
    const data = this.currentNodeData(id);
    if (!data) return;
    this.selectNode(id);
    const nx = data.pos[0];
    const ny = data.pos[1];
    const nz = data.pos[2];
    const plane = new this.THREE.Plane(new this.THREE.Vector3(0, 0, 1), -nz);
    const hitPoint = new this.THREE.Vector3(nx, ny, nz);
    raycaster.ray.intersectPlane(plane, hitPoint);
    this.dragState = {
      kind: "xy",
      id,
      pointerId: event.pointerId,
      startClientX: event.clientX,
      startClientY: event.clientY,
      moved: false,
      active: false,
      plane,
      offsetX: nx - hitPoint.x,
      offsetY: ny - hitPoint.y,
      startPos: data.pos.slice(),
      currentPos: data.pos.slice()
    };
  },

  handleCanvasPointerMove(event) {
    if (event.buttons) {
      this.hideHoverCard();
      if (this.heatProbeEl) {
        this.heatProbeEl.textContent = "";
        this.heatProbeEl.hidden = true;
      }
    }
    if (this.heatProbeEl && this.heatProbeEl.hidden && !this.dragState) {
      this.heatProbeEl.hidden = false;
    }
    if (this.wallDownValid) {
      const wd = Math.hypot(event.clientX - this.wallDownClientX, event.clientY - this.wallDownClientY);
      if (wd >= 5) {
        this.wallDownValid = false;
        this.wallDownPendingId = null;
      }
    }
    if (this.dragState) {
      const drag = this.dragState;
      if (drag.pointerId != null && event.pointerId != null && drag.pointerId !== event.pointerId) return;
      if (drag.kind === "xy" && !drag.active) {
        const dist = Math.hypot(event.clientX - drag.startClientX, event.clientY - drag.startClientY);
        if (dist < 4) return;
        drag.active = true;
        drag.moved = true;
        if (this.controls) this.controls.enabled = false;
      } else {
        drag.moved = true;
      }
      const raycaster = this.castRay(event);
      if (!raycaster) return;
      const point = new this.THREE.Vector3();
      if (!raycaster.ray.intersectPlane(drag.plane, point)) return;
      if (drag.kind === "xy") {
        const nx = point.x + drag.offsetX;
        const ny = point.y + drag.offsetY;
        drag.currentPos = [nx, ny, drag.startPos[2]];
        this.moveNodeVisual(drag.id, nx, ny, drag.startPos[2]);
      } else {
        const z = clamp(point.z - drag.offsetZ, -5, 10);
        drag.currentPos = [drag.startPos[0], drag.startPos[1], z];
        this.moveNodeVisual(drag.id, drag.startPos[0], drag.startPos[1], z);
      }
      if (this.reducedMotion) this.requestRender();
      return;
    }
    if (!this.active || event.buttons) return;
    const raycaster = this.castRay(event);
    if (!raycaster) return;
    const hits = this.pathHitMeshes && this.pathHitMeshes.length ? raycaster.intersectObjects(this.pathHitMeshes, false) : [];
    if (!hits.length) {
      if (this.hoveredPathKey) this.setHoveredPath(null, null);
      this.hideHoverCard();
      this.updateHeatProbe(raycaster, event, false);
      return;
    }
    const key = hits[0].object.userData.pathKey;
    const entry = key != null ? this.paths.get(key) : null;
    if (!entry || entry.visible === false) {
      if (this.hoveredPathKey) this.setHoveredPath(null, null);
      this.hideHoverCard();
      this.updateHeatProbe(raycaster, event, false);
      return;
    }
    const path = entry.pathData || entry.path || null;
    if (!path) {
      if (this.hoveredPathKey) this.setHoveredPath(null, null);
      this.hideHoverCard();
      this.updateHeatProbe(raycaster, event, false);
      return;
    }
    if (key !== this.hoveredPathKey) this.setHoveredPath(key, path);
    this.showHoverCard(key, path, event);
    if (this.heatProbeEl) {
      this.heatProbeEl.textContent = "";
      this.heatProbeEl.hidden = true;
    }
  },

  handleCanvasPointerLeave(event) {
    this.hideHoverCard();
    if (this.hoveredPathKey) this.setHoveredPath(null, null);
    if (this.heatProbeEl) {
      this.heatProbeEl.textContent = "";
      this.heatProbeEl.hidden = true;
    }
    this.wallDownValid = false;
    this.wallDownPendingId = null;
    this.wallDownPointerId = null;
  },

  updateHeatProbe(raycaster, event, forceHide) {
    const el = this.heatProbeEl;
    if (!el) return;
    if (forceHide || !this.heatmapOn || !this.active || this.dragState || this.hoveredPathKey || !this.currentBounds || !this.frame) {
      el.textContent = "";
      el.hidden = true;
      return;
    }
    if (!raycaster || !raycaster.ray) return;
    const plane = this.heatPlane || (() => {
      const p = new this.THREE.Plane(new this.THREE.Vector3(0, 0, 1), 0);
      this.heatPlane = p;
      return p;
    })();
    if (!this.heatHitPoint) this.heatHitPoint = new this.THREE.Vector3();
    const hit = raycaster.ray.intersectPlane(plane, this.heatHitPoint);
    if (!hit) {
      el.textContent = "";
      el.hidden = true;
      return;
    }
    const x = this.heatHitPoint.x;
    const y = this.heatHitPoint.y;
    const b = this.currentBounds;
    if (!Number.isFinite(x) || !Number.isFinite(y) || x < b.minX || x > b.maxX || y < b.minY || y > b.maxY) {
      el.textContent = "";
      el.hidden = true;
      return;
    }
    if (!this.heatTxFlat || !this.heatWallSegs || !this.heatLam) {
      el.textContent = "";
      el.hidden = true;
      return;
    }
    const txs = this.heatTxFlat;
    const segs = this.heatWallSegs;
    const lam = this.heatLam;
    let best = -Infinity;
    let bestD = 0;
    let bestWalls = 0;
    for (let t = 0; t < txs.length; t += 3) {
      const txX = txs[t];
      const tyY = txs[t + 1];
      const tzZ = txs[t + 2];
      const dx = x - txX;
      const dy = y - tyY;
      const d3d = Math.max(Math.hypot(dx, dy, -tzZ), 0.05);
      const fspl = 20 * Math.log10(4 * Math.PI * d3d / lam);
      let wallLoss = 0;
      let wallCount = 0;
      for (let s = 0; s < segs.length; s += 1) {
        const seg = segs[s];
        const wallDx = seg.bx - seg.ax;
        const wallDy = seg.by - seg.ay;
        const rayDx = x - txX;
        const rayDy = y - tyY;
        const denom = rayDx * wallDy - rayDy * wallDx;
        if (Math.abs(denom) < 1e-12) continue;
        const u = ((seg.ax - txX) * wallDy - (seg.ay - tyY) * wallDx) / denom;
        const t = ((seg.ax - txX) * rayDy - (seg.ay - tyY) * rayDx) / denom;
        if (t > 0.02 && t < 0.98 && u > 0 && u < 1) {
          wallLoss += seg.loss;
          wallCount += 1;
        }
      }
      const dbm = this.heatTxPower + this.heatTxGain + this.heatRxGain - this.heatCableLoss - fspl - wallLoss;
      if (dbm > best) {
        best = dbm;
        bestD = d3d;
        bestWalls = wallCount;
      }
    }
    if (!Number.isFinite(best)) {
      el.textContent = "";
      el.hidden = true;
      return;
    }
    el.textContent = "Probe " + best.toFixed(1) + " dBm \u00b7 " + bestD.toFixed(1) + "m \u00b7 " + bestWalls + "w";
    el.hidden = false;
  },

  maybeFireWallClick(event) {
    if (!this.wallDownValid || this.wallDownPendingId == null) return;
    if (this.wallDownPointerId != null && event.pointerId != null && this.wallDownPointerId !== event.pointerId) return;
    const dist = Math.hypot((event.clientX || 0) - this.wallDownClientX, (event.clientY || 0) - this.wallDownClientY);
    if (dist >= 5) return;
    if (this.dragState) return;
    const id = this.wallDownPendingId;
    this.wallDownValid = false;
    this.wallDownPendingId = null;
    this.wallDownPointerId = null;
    try {
      window.dispatchEvent(new CustomEvent("chronos:wall-select", { detail: { id } }));
    } catch (_error) {}
  },

  handleCanvasPointerUp(event) {
    if (this.wallDownValid) this.maybeFireWallClick(event);
    else {
      this.wallDownValid = false;
      this.wallDownPendingId = null;
      this.wallDownPointerId = null;
    }
    const drag = this.dragState;
    if (!drag) return;
    if (drag.pointerId != null && event.pointerId != null && drag.pointerId !== event.pointerId) return;
    this.dragState = null;
    if (this.controls) this.controls.enabled = true;
    if (!drag.moved) return;
    if (drag.kind === "xy") {
      const pos = drag.currentPos || drag.startPos;
      const x = Number(pos[0]) || 0;
      const y = Number(pos[1]) || 0;
      this.pushEvent("commit_geometry", { kind: "node", id: drag.id, pos: [x, y] });
    } else if (drag.kind === "z") {
      const z = clamp(Number((drag.currentPos || drag.startPos)[2]) || 0, -5, 10);
      this.pushEvent("set_node_z", { id: drag.id, value: String(z) });
    }
    if (this.reducedMotion) this.requestRender();
  },

  handleCanvasPointerCancel(event) {
    this.wallDownValid = false;
    this.wallDownPendingId = null;
    this.wallDownPointerId = null;
    const drag = this.dragState;
    if (!drag) return;
    if (drag.pointerId != null && event.pointerId != null && drag.pointerId !== event.pointerId) return;
    this.dragState = null;
    if (this.controls) this.controls.enabled = true;
    if (this.frame && this.scene) {
      this.syncNodes(this.frame.nodes || [], this.currentBounds || this.frameBounds(this.frame));
    }
    if (this.reducedMotion) this.requestRender();
  },

  handleStageKeyDown(event) {
    if (!this.active) return;
    const tag = event.target && event.target.tagName;
    if (tag === "SELECT" || tag === "INPUT" || tag === "TEXTAREA") return;
    const activeEl = document.activeElement;
    const focused =
      activeEl === this.el ||
      (this.renderer && activeEl === this.renderer.domElement) ||
      (activeEl && this.el.contains(activeEl));
    if (!focused) return;
    if (event.key === "Tab") return;
    if (event.key === "h" || event.key === "H") {
      this.setHeatmapOn(!this.heatmapOn);
      event.preventDefault();
      return;
    }
    if (event.key === "w" || event.key === "W") {
      this.setPulsesOn(!this.pulsesOn);
      event.preventDefault();
      return;
    }
    if (event.key === "[" || event.key === "]" || event.key === "n" || event.key === "N") {
      const ids = this.nodeOrder && this.nodeOrder.length ? this.nodeOrder : Array.from(this.nodes.keys());
      if (!ids.length) return;
      const currentIndex = ids.indexOf(this.selectedNodeId);
      let nextIndex;
      if (event.key === "]" || event.key === "N") {
        nextIndex = currentIndex < 0 ? 0 : (currentIndex + 1) % ids.length;
      } else {
        nextIndex = currentIndex < 0 ? ids.length - 1 : (currentIndex - 1 + ids.length) % ids.length;
      }
      this.selectNode(ids[nextIndex]);
      event.preventDefault();
      return;
    }
    if (this.selectedNodeId != null) {
      const step = 0.25;
      if (
        event.key === "ArrowLeft" ||
        event.key === "ArrowRight" ||
        event.key === "ArrowUp" ||
        event.key === "ArrowDown"
      ) {
        const data = this.currentNodeData(this.selectedNodeId);
        if (data) {
          let nx = data.pos[0];
          let ny = data.pos[1];
          if (event.key === "ArrowLeft") nx -= step;
          if (event.key === "ArrowRight") nx += step;
          if (event.key === "ArrowUp") ny += step;
          if (event.key === "ArrowDown") ny -= step;
          this.moveNodeVisual(this.selectedNodeId, nx, ny, data.pos[2]);
          this.pushEvent("commit_geometry", { kind: "node", id: this.selectedNodeId, pos: [nx, ny] });
          event.preventDefault();
          return;
        }
      } else if (event.key === "PageUp" || event.key === "PageDown") {
        const data = this.currentNodeData(this.selectedNodeId);
        if (data) {
          const z = clamp(data.pos[2] + (event.key === "PageUp" ? step : -step), -5, 10);
          this.moveNodeVisual(this.selectedNodeId, data.pos[0], data.pos[1], z);
          this.pushEvent("set_node_z", { id: this.selectedNodeId, value: String(z) });
          event.preventDefault();
          return;
        }
      }
    }
    let handled = true;
    if (event.key === "1") this.setViewPreset("perspective");
    else if (event.key === "2") this.setViewPreset("top");
    else if (event.key === "3") this.setViewPreset("isometric");
    else if (event.key === "f" || event.key === "F") this.fitView();
    else handled = false;
    if (handled) event.preventDefault();
  },

  setColorBy(mode) {
    const allowed = ["kind", "gain", "delay", "doppler"];
    if (!allowed.includes(mode)) return;
    this.colorBy = mode;
    if (this.colorBySelect) this.colorBySelect.value = mode;
    if (this.frame && this.scene) {
      this.syncPaths(this.frame.paths || [], this.frameBounds(this.frame));
      this.reconcileHoveredPath();
    }
    if (this.reducedMotion) this.requestRender();
  },

  setDynamicRangeDb(value) {
    this.heatmapDirty = true;
    const numeric = Number(value);
    if (!Number.isFinite(numeric)) return;
    const gate = numeric > 0 ? -numeric : numeric;
    this.dynamicRangeDb = clamp(gate, -80, 0);
    if (this.dynamicRangeInput) this.dynamicRangeInput.value = String(Math.abs(this.dynamicRangeDb));
    if (this.dynamicRangeValueEl) this.dynamicRangeValueEl.textContent = `${this.dynamicRangeDb} dB`;
    if (this.frame && this.scene) {
      this.syncPaths(this.frame.paths || [], this.frameBounds(this.frame));
      this.reconcileHoveredPath();
    }
    if (this.reducedMotion) this.requestRender();
  },

  buildCraftControls() {
    if (this.craftControlsEl || !this.el) return;
    const wrap = document.createElement("div");
    wrap.className = "scene-3d-craft-hud";
    const colorGroup = document.createElement("div");
    colorGroup.className = "scene-3d-craft-group";
    const colorLabel = document.createElement("label");
    colorLabel.textContent = "Color";
    const select = document.createElement("select");
    select.className = "scene-3d-craft-select";
    select.title = "Color paths by kind, gain, delay, or Doppler";
    [["kind", "Kind"], ["gain", "Gain"], ["delay", "Delay"], ["doppler", "Doppler"]].forEach(([value, label]) => {
      const option = document.createElement("option");
      option.value = value;
      option.textContent = label;
      select.appendChild(option);
    });
    select.value = this.colorBy || "kind";
    select.addEventListener("change", () => this.setColorBy(select.value));
    colorGroup.appendChild(colorLabel);
    const selectWrap = document.createElement("span");
    selectWrap.className = "select-wrap";
    selectWrap.appendChild(select);
    colorGroup.appendChild(selectWrap);
    wrap.appendChild(colorGroup);
    const gateGroup = document.createElement("div");
    gateGroup.className = "scene-3d-craft-group";
    const gateLabel = document.createElement("label");
    gateLabel.textContent = "Gate";
    const range = document.createElement("input");
    range.type = "range";
    range.className = "scene-3d-craft-range";
    range.min = "10";
    range.max = "80";
    range.step = "5";
    range.value = String(Math.abs(this.dynamicRangeDb != null ? this.dynamicRangeDb : -40));
    range.title = "Dynamic-range gate in dB below the strongest path";
    range.addEventListener("input", () => this.setDynamicRangeDb(-Number(range.value)));
    const gateValue = document.createElement("span");
    gateValue.className = "scene-3d-craft-val";
    gateValue.textContent = `${this.dynamicRangeDb} dB`;
    gateGroup.appendChild(gateLabel);
    gateGroup.appendChild(range);
    gateGroup.appendChild(gateValue);
    wrap.appendChild(gateGroup);
    const presets = document.createElement("div");
    presets.className = "scene-3d-craft-presets";
    [["perspective", "1", "Perspective view (1)"], ["top", "2", "Top-down view (2)"], ["isometric", "3", "Isometric view (3)"], ["fit", "Fit", "Fit view (F)"]].forEach(([preset, text, title]) => {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "scene-3d-craft-btn";
      button.textContent = text;
      button.title = title;
      button.addEventListener("click", () => this.setViewPreset(preset));
      presets.appendChild(button);
    });
    wrap.appendChild(presets);
    const layerGroup = document.createElement("div");
    layerGroup.className = "scene-3d-craft-group";
    const heatBtn = document.createElement("button");
    heatBtn.type = "button";
    heatBtn.className = "scene-3d-craft-btn";
    heatBtn.textContent = "Heatmap";
    heatBtn.title = "Toggle RF heatmap (H)";
    heatBtn.addEventListener("click", () => this.setHeatmapOn(!this.heatmapOn));
    const pulsesBtn = document.createElement("button");
    pulsesBtn.type = "button";
    pulsesBtn.className = "scene-3d-craft-btn";
    pulsesBtn.textContent = "Pulses";
    pulsesBtn.title = "Toggle wavefront pulses (W)";
    pulsesBtn.addEventListener("click", () => this.setPulsesOn(!this.pulsesOn));
    layerGroup.appendChild(heatBtn);
    layerGroup.appendChild(pulsesBtn);
    wrap.appendChild(layerGroup);
    this.heatButton = heatBtn;
    this.pulsesButton = pulsesBtn;
    this.syncLayerButtons();
    this.colorBySelect = select;
    this.dynamicRangeInput = range;
    this.dynamicRangeValueEl = gateValue;
    this.craftControlsEl = wrap;
    this.el.appendChild(wrap);
  },

  setHeatmapOn(on) {
    this.heatmapOn = on === true;
    this.heatmapDirty = true;
    if (this.heatmapMesh) this.heatmapMesh.visible = this.heatmapOn;
    if (this.heatmapLegendEl) this.heatmapLegendEl.style.display = this.heatmapOn ? "" : "none";
    this.syncLayerButtons();
    if (this.reducedMotion) this.requestRender();
  },

  setPulsesOn(on) {
    this.pulsesOn = on === true;
    if (this.pulseGroup) this.pulseGroup.visible = this.pulsesOn && !this.reducedMotion;
    this.syncLayerButtons();
    if (this.reducedMotion) this.requestRender();
  },

  syncLayerButtons() {
    if (this.heatButton) {
      this.heatButton.setAttribute("aria-pressed", this.heatmapOn ? "true" : "false");
      this.heatButton.classList.toggle("is-active", this.heatmapOn);
      this.heatButton.classList.toggle("is-off", !this.heatmapOn);
    }
    if (this.pulsesButton) {
      this.pulsesButton.setAttribute("aria-pressed", this.pulsesOn ? "true" : "false");
      this.pulsesButton.classList.toggle("is-active", this.pulsesOn);
      this.pulsesButton.classList.toggle("is-off", !this.pulsesOn);
    }
  },

  handleChronosCamera(event) {
    const detail = (event && event.detail) || {};
    const preset = detail.preset || detail.view || detail.camera;
    if (preset) this.setViewPreset(String(preset));
  },

  handleChronosLayer(event) {
    const detail = (event && event.detail) || {};
    const layer = detail.layer || detail.name || detail.id;
    if (!layer) return;
    const toggled = detail.toggle === true;
    if (layer === "heatmap" || layer === "heat") {
      this.setHeatmapOn(toggled ? !this.heatmapOn : detail.on !== false && detail.visible !== false);
    } else if (layer === "pulses" || layer === "pulse" || layer === "wavefront") {
      this.setPulsesOn(toggled ? !this.pulsesOn : detail.on !== false && detail.visible !== false);
    }
  },

  handleChronosPdpHover(event) {
    const detail = (event && event.detail) || {};
    const key = detail.key != null ? detail.key : detail.pathKey != null ? detail.pathKey : null;
    const path = detail.path || (key != null ? ((this.paths.get(key) || {}).pathData || null) : null);
    if (key && path) this.setHoveredPath(key, path, { fromExternal: true });
    else if (key && this.paths.has(key)) {
      const entry = this.paths.get(key);
      this.setHoveredPath(key, entry.pathData || entry.path || null, { fromExternal: true });
    } else if (!key) this.setHoveredPath(null, null, { fromExternal: true });
  },

  buildHeatmap() {
    const THREE = this.THREE;
    if (!THREE || !this.world) return;
    const stops = [SCENE3D_COLORS.background, SCENE3D_COLORS.gridStrong, SCENE3D_COLORS.statistical, SCENE3D_COLORS.los, SCENE3D_COLORS.reflection];
    const lut = new Uint8Array(256 * 3);
    for (let i = 0; i < 256; i += 1) {
      const t = i / 255;
      const seg = Math.min(stops.length - 2, Math.floor(t * (stops.length - 1)));
      const local = t * (stops.length - 1) - seg;
      const c0 = stops[seg];
      const c1 = stops[seg + 1];
      const r0 = (c0 >> 16) & 255;
      const g0 = (c0 >> 8) & 255;
      const b0 = c0 & 255;
      const r1 = (c1 >> 16) & 255;
      const g1 = (c1 >> 8) & 255;
      const b1 = c1 & 255;
      lut[i * 3] = Math.round(r0 + (r1 - r0) * local);
      lut[i * 3 + 1] = Math.round(g0 + (g1 - g0) * local);
      lut[i * 3 + 2] = Math.round(b0 + (b1 - b0) * local);
    }
    this.heatmapLut = lut;
    this.heatmapData = new Uint8Array(64 * 64 * 4);
    this.heatmapTexture = new THREE.DataTexture(this.heatmapData, 64, 64, THREE.RGBAFormat);
    this.heatmapTexture.minFilter = THREE.LinearFilter;
    this.heatmapTexture.magFilter = THREE.LinearFilter;
    this.heatmapTexture.generateMipmaps = false;
    this.heatmapTexture.needsUpdate = true;
    const heatGeo = this.trackGeometry(new THREE.PlaneGeometry(1, 1));
    const heatMat = new THREE.MeshBasicMaterial({ map: this.heatmapTexture, transparent: true, opacity: 0.85, depthWrite: false });
    this.materials.heatmap = heatMat;
    this.heatmapMesh = new THREE.Mesh(heatGeo, heatMat);
    this.heatmapMesh.position.z = 0.008;
    this.heatmapMesh.renderOrder = 1;
    this.heatmapMesh.visible = this.heatmapOn;
    this.world.add(this.heatmapMesh);

    if (!this.heatmapLegendEl) {
      const legend = document.createElement("div");
      legend.className = "scene-3d-heat-legend";
      const canvas = document.createElement("canvas");
      canvas.width = 96;
      canvas.height = 10;
      canvas.style.cssText = "width:96px;height:10px;display:block;border-radius:2px;";
      const labels = document.createElement("div");
      labels.style.cssText = "display:flex;justify-content:space-between;width:96px;font-size:11px;gap:8px;";
      const floorEl = document.createElement("span");
      floorEl.textContent = "";
      const peakEl = document.createElement("span");
      peakEl.textContent = "";
      labels.appendChild(floorEl);
      labels.appendChild(peakEl);
      const probeEl = document.createElement("span");
      probeEl.className = "scene-3d-heat-probe";
      probeEl.style.cssText = "display:block;font-size:11px;line-height:1.4;margin-top:2px;";
      probeEl.textContent = "";
      probeEl.hidden = true;
      legend.appendChild(canvas);
      legend.appendChild(labels);
      legend.appendChild(probeEl);
      this.heatmapLegendEl = legend;
      this.heatmapLegendCanvas = canvas;
      this.heatmapPeakEl = peakEl;
      this.heatmapFloorEl = floorEl;
      this.heatProbeEl = probeEl;
      this.el.appendChild(legend);
      this.paintHeatLegend(null, null);
    }
  },

  paintHeatLegend(peak, floor) {
    const canvas = this.heatmapLegendCanvas;
    if (!canvas || !this.heatmapLut) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    const w = canvas.width || 96;
    const h = canvas.height || 10;
    const img = ctx.createImageData(w, h);
    for (let x = 0; x < w; x += 1) {
      const idx = Math.floor((x / Math.max(1, w - 1)) * 255);
      const r = this.heatmapLut[idx * 3];
      const g = this.heatmapLut[idx * 3 + 1];
      const b = this.heatmapLut[idx * 3 + 2];
      for (let y = 0; y < h; y += 1) {
        const o = (y * w + x) * 4;
        img.data[o] = r;
        img.data[o + 1] = g;
        img.data[o + 2] = b;
        img.data[o + 3] = 255;
      }
    }
    ctx.putImageData(img, 0, 0);
    if (this.heatmapPeakEl) this.heatmapPeakEl.textContent = peak != null && Number.isFinite(peak) ? peak.toFixed(1) + " dBm" : "";
    if (this.heatmapFloorEl) this.heatmapFloorEl.textContent = floor != null && Number.isFinite(floor) ? floor.toFixed(1) + " dBm" : "";
  },

  buildPulses() {
    const THREE = this.THREE;
    if (!THREE || !this.world) return;
    this.pulseGroup = new THREE.Group();
    this.pulseGroup.visible = this.pulsesOn && !this.reducedMotion;
    const pulseGeo = this.trackGeometry(new THREE.SphereGeometry(1, 10, 8));
    const pulseMat = new THREE.MeshBasicMaterial({ transparent: true, opacity: 0.95, blending: THREE.AdditiveBlending, depthWrite: false });
    this.materials.pulse = pulseMat;
    this.pulseMesh = new THREE.InstancedMesh(pulseGeo, pulseMat, 128);
    this.pulseMesh.instanceMatrix.setUsage(THREE.DynamicDrawUsage);
    this.pulseMesh.frustumCulled = false;
    this.pulseGroup.add(this.pulseMesh);
    this.world.add(this.pulseGroup);
    this.txRings = [];
    this.pulseClock = 0;
    this.pulseLastNow = 0;
  },

  syncFrame(frame) {
    if (!this.scene) return;
    const bounds = this.frameBounds(frame);
    this.currentBounds = bounds;
    const key = [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].join(":");
    if (key !== this.boundsKey) {
      this.boundsKey = key;
      this.syncGrid(bounds);
      this.userOrbited = false;
      this.hasFramed = false;
    }
    this.syncWalls(frame.walls || []);
    this.syncPaths(frame.paths || [], bounds);
    this.syncNodes(frame.nodes || [], bounds);
    this.heatmapDirty = true;
    this.updatePulseRings(frame);
    if (!this.hasFramed) {
      this.frameCamera(bounds);
      this.hasFramed = true;
    }
    this.reconcileHoveredPath();
    this.updateHud(frame.paths || []);
    this.resolveLabelOverlaps();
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
    const visiblePart =
      this.visiblePathCount != null ? ` \u00b7 ${this.visiblePathCount}/${this.totalPathCount || paths.length} visible` : "";
    this.hudEl.textContent = (parts.length ? parts.join(" \u00b7 ") : "0 paths") + visiblePart;
  },

  updateHeatmapIfDirty() {
    if (!this.heatmapDirty || !this.heatmapOn || !this.THREE || !this.world) return;
    this.heatmapDirty = false;
    if (!this.frame) return;
    const THREE = this.THREE;
    const frame = this.frame;
    const bounds = this.currentBounds || this.frameBounds(frame);
    const walls = frame.walls || [];
    const nodes = frame.nodes || [];
    const txNodes = nodes.filter((n) => n.type === "tx" && n.pos);
    this.heatmapHash = JSON.stringify([
      bounds.minX, bounds.minY, bounds.maxX, bounds.maxY,
      txNodes.map((n) => n.pos.join(",")),
      walls.map((w) => (w.vertices || []).map((v) => v.join(",")).join(";")),
      this.dynamicRangeDb
    ]);
    if (this.heatmapMesh) {
      const w = Math.max(bounds.maxX - bounds.minX, 0.001);
      const h = Math.max(bounds.maxY - bounds.minY, 0.001);
      this.heatmapMesh.position.set(bounds.cx, bounds.cy, 0.008);
      this.heatmapMesh.scale.set(w, h, 1);
      this.heatmapMesh.renderOrder = 1;
      this.heatmapMesh.visible = this.heatmapOn;
    }
    if (this.heatmapLegendEl) this.heatmapLegendEl.style.display = this.heatmapOn ? "" : "none";
    if (!this.heatmapTexture || !this.heatmapData || !this.heatmapLut) return;
    const metrics = frame.metrics || frame.meta || {};
    const carrierHz = metrics.carrier_freq_hz ?? 2.4e9;
    const lam = 299792458 / (Number(carrierHz) || 2.4e9);
    const txPower = metrics.tx_power_dbm ?? 10;
    const txGain = metrics.tx_gain_dbi ?? 0;
    const rxGain = metrics.rx_gain_dbi ?? 0;
    const cableLoss = metrics.cable_loss_db ?? 2.0;
    const wallSegs = [];
    walls.forEach((wall) => {
      const vs = wall.vertices || [];
      const loss = wall.transmission_loss_db != null ? Number(wall.transmission_loss_db) : wall.loss_db != null ? Number(wall.loss_db) : 10;
      for (let i = 0; i < vs.length; i += 1) {
        const a = vs[i];
        const b = vs[(i + 1) % vs.length];
        wallSegs.push({ ax: Number(a[0]) || 0, ay: Number(a[1]) || 0, bx: Number(b[0]) || 0, by: Number(b[1]) || 0, loss });
      }
    });
    this.heatWallSegs = wallSegs;
    this.heatLam = lam;
    this.heatTxPower = Number(txPower);
    this.heatTxGain = Number(txGain);
    this.heatRxGain = Number(rxGain);
    this.heatCableLoss = Number(cableLoss);
    const txFlat = [];
    txNodes.forEach((tx) => {
      txFlat.push(Number(tx.pos[0]) || 0, Number(tx.pos[1]) || 0, Number(tx.pos[2]) || 0);
    });
    this.heatTxFlat = txFlat;
    const N = 64;
    const vals = new Float32Array(N * N);
    let peak = -Infinity;
    for (let row = 0; row < N; row += 1) {
      const y = bounds.minY + ((N - 1 - row) / (N - 1)) * (bounds.maxY - bounds.minY);
      for (let col = 0; col < N; col += 1) {
        const x = bounds.minX + (col / (N - 1)) * (bounds.maxX - bounds.minX);
        let best = -Infinity;
        txNodes.forEach((tx) => {
          const txX = Number(tx.pos[0]) || 0;
          const tyY = Number(tx.pos[1]) || 0;
          const tzZ = Number(tx.pos[2]) || 0;
          const d3d = Math.max(Math.hypot(x - txX, y - tyY, -tzZ), 0.05);
          const fspl = 20 * Math.log10(4 * Math.PI * d3d / lam);
          let wallLoss = 0;
          wallSegs.forEach((seg) => {
            const wallDx = seg.bx - seg.ax;
            const wallDy = seg.by - seg.ay;
            const rayDx = x - txX;
            const rayDy = y - tyY;
            const denom = wallDx * rayDy - wallDy * rayDx;
            if (Math.abs(denom) < 1e-12) return;
            const t = ((seg.ax - txX) * rayDy - (seg.ay - tyY) * rayDx) / denom;
            const u = ((seg.ax - txX) * wallDy - (seg.ay - tyY) * wallDx) / denom;
            if (t > 0.02 && t < 0.98 && u > 0 && u < 1) wallLoss += seg.loss;
          });
          const dbm = Number(txPower) + Number(txGain) + Number(rxGain) - Number(cableLoss) - fspl - wallLoss;
          if (dbm > best) best = dbm;
        });
        const v = txNodes.length ? best : -120;
        vals[row * N + col] = v;
        if (v > peak) peak = v;
      }
    }
    const dyn = this.dynamicRangeDb != null && Number.isFinite(Number(this.dynamicRangeDb)) ? Number(this.dynamicRangeDb) : -40;
    const floor = Number.isFinite(peak) ? peak + dyn : -120;
    for (let i = 0; i < N * N; i += 1) {
      const v = vals[i];
      const t = peak === floor ? 0 : Math.max(0, Math.min(1, (v - floor) / (peak - floor || 1)));
      const idx = Math.round(t * 255);
      this.heatmapData[i * 4] = this.heatmapLut[idx * 3];
      this.heatmapData[i * 4 + 1] = this.heatmapLut[idx * 3 + 1];
      this.heatmapData[i * 4 + 2] = this.heatmapLut[idx * 3 + 2];
      this.heatmapData[i * 4 + 3] = t <= 0.04 ? 0 : Math.round(((t - 0.04) / 0.96) * 185);
    }
    if (this.heatmapTexture) this.heatmapTexture.needsUpdate = true;
    this.paintHeatLegend(Number.isFinite(peak) ? peak : null, Number.isFinite(floor) ? floor : null);
  },

  updatePulseRings(frame) {
    const THREE = this.THREE;
    if (!THREE || !this.pulseGroup || !this.world) return;
    this.txRings.forEach((r) => {
      if (r.group && this.pulseGroup) this.pulseGroup.remove(r.group);
      if (r.geometry) this.releaseGeometry(r.geometry);
      if (r.material) r.material.dispose();
    });
    this.txRings = [];
    const txNodes = ((frame && frame.nodes) || []).filter((n) => n.type === "tx" && n.pos);
    txNodes.forEach((tx) => {
      const x = Number(tx.pos[0]) || 0;
      const y = Number(tx.pos[1]) || 0;
      for (let i = 0; i < 3; i += 1) {
        const geo = this.trackGeometry(new THREE.RingGeometry(0.9, 1, 48));
        const base = SCENE3D_COLORS.tx;
        const mat = new THREE.MeshBasicMaterial({ color: base, transparent: true, opacity: 0.5 - i * 0.12, depthWrite: false, side: THREE.DoubleSide });
        const mesh = new THREE.Mesh(geo, mat);
        mesh.position.set(x, y, 0.02 + i * 0.01);
        mesh.rotation.x = 0;
        mesh.renderOrder = 2;
        this.pulseGroup.add(mesh);
        this.txRings.push({ mesh, geometry: geo, material: mat, group: mesh, phase: i / 3, x, y });
      }
    });
  },

  updatePulses() {
    const THREE = this.THREE;
    if (!THREE) return;
    const now = performance.now();
    const tickAdvancing = this.frame != null;
    if (this.pulsesOn && !this.reducedMotion && tickAdvancing) {
      const dt = this.pulseLastNow ? Math.min((now - this.pulseLastNow) / 1000, 0.1) : 0;
      this.pulseClock += dt;
    }
    this.pulseLastNow = now;
    if (this.pulseGroup) this.pulseGroup.visible = this.pulsesOn && !this.reducedMotion;
    this.txRings.forEach((r) => {
      if (!r.mesh) return;
      const phase = (this.pulseClock * 0.5 + (r.phase || 0)) % 1;
      const radius = 0.2 + phase * 2.2;
      r.mesh.scale.set(radius, radius, 1);
      r.mesh.position.z = 0.02 + (r.phase || 0) * 0.01;
      if (r.material) r.material.opacity = (0.55 * (1 - phase) + 0.05);
    });
    if (!this.pulseGroup || !this.pulseMesh || !this.pulsesOn || this.reducedMotion || !tickAdvancing) {
      if (this.pulseMesh) this.pulseMesh.count = 0;
      return;
    }
    const entries = [];
    let maxExcessPop = 0;
    const delays = [];
    this.paths.forEach((entry) => {
      if (!entry || !entry.positions || entry.visible === false) return;
      const p = entry.pathData || entry.path;
      const d = p ? pathDelayNs(p) : null;
      delays.push(d);
      if (d != null && Number.isFinite(d)) maxExcessPop = Math.max(maxExcessPop, d);
    });
    const maxExcess = Math.max(maxExcessPop, 1);
    let idx = 0;
    const dummy = new THREE.Object3D();
    const span = (this.currentBounds && this.currentBounds.span) || 10;
    const baseR = clamp(span * 0.008, 0.02, 0.12);
    this.paths.forEach((entry) => {
      if (idx >= 128) return;
      if (!entry || !entry.positions || entry.visible === false) return;
      const pos = entry.positions;
      if (!pos || pos.length < 6) return;
      const p = entry.pathData || entry.path;
      const delay = p ? pathDelayNs(p) : null;
      const excess = delay != null && Number.isFinite(delay) ? delay : 0;
      const start = 0.45 * (excess / maxExcess);
      let totalLen = 0;
      const segs = [];
      for (let i = 0; i < pos.length - 3; i += 3) {
        const ax = pos[i];
        const ay = pos[i + 1];
        const az = pos[i + 2];
        const bx = pos[i + 3];
        const by = pos[i + 4];
        const bz = pos[i + 5];
        const len = Math.hypot(bx - ax, by - ay, bz - az);
        segs.push({ ax, ay, az, bx, by, bz, len });
        totalLen += len;
      }
      if (totalLen < 1e-6) return;
      const speed = 0.55;
      const trav = ((this.pulseClock * speed + start) % 1 + 1) % 1;
      const target = trav * totalLen;
      let acc = 0;
      let px = pos[0];
      let py = pos[1];
      let pz = pos[2];
      for (const seg of segs) {
        if (acc + seg.len >= target) {
          const lt = seg.len > 0 ? (target - acc) / seg.len : 0;
          px = seg.ax + (seg.bx - seg.ax) * lt;
          py = seg.ay + (seg.by - seg.ay) * lt;
          pz = seg.az + (seg.bz - seg.az) * lt;
          break;
        }
        acc += seg.len;
      }
      dummy.position.set(px, py, pz);
      dummy.scale.setScalar(baseR);
      dummy.rotation.set(0, 0, 0);
      dummy.updateMatrix();
      this.pulseMesh.setMatrixAt(idx, dummy.matrix);
      idx += 1;
    });
    this.pulseMesh.count = idx;
    if (this.pulseMesh.instanceMatrix) this.pulseMesh.instanceMatrix.needsUpdate = true;
    void entries;
  },

  syncGrid(bounds) {
    const THREE = this.THREE;
    const span = (bounds && bounds.span) || 10;
    if (this.scene && THREE && THREE.Fog) {
      this.scene.fog = new THREE.Fog(SCENE3D_COLORS.background, span * 3.5, span * 12);
    }
    if (!THREE || !this.world) return;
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

    const outerMinor = [];
    const outerStep = step * 5;
    const outerMinX = bounds.cx - 3 * span;
    const outerMaxX = bounds.cx + 3 * span;
    const outerMinY = bounds.cy - 3 * span;
    const outerMaxY = bounds.cy + 3 * span;
    const outerStartX = Math.ceil(outerMinX / outerStep) * outerStep;
    const outerStartY = Math.ceil(outerMinY / outerStep) * outerStep;
    for (let x = outerStartX; x <= outerMaxX; x += outerStep) {
      if (x >= bounds.minX - 1e-6 && x <= bounds.maxX + 1e-6) continue;
      outerMinor.push(x, outerMinY, 0, x, outerMaxY, 0);
    }
    for (let y = outerStartY; y <= outerMaxY; y += outerStep) {
      if (y >= bounds.minY - 1e-6 && y <= bounds.maxY + 1e-6) continue;
      outerMinor.push(outerMinX, y, 0, outerMaxX, y, 0);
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
    addLines(outerMinor, this.materials.grid);
    this.world.add(this.grid);
  },

  wallMaterialFor(wall) {
    const THREE = this.THREE;
    const kind = String((wall && (wall.material || wall.type || wall.kind)) || "").toLowerCase();
    const base = SCENE3D_COLORS.wall;
    const r = ((base >> 16) & 255);
    const g = ((base >> 8) & 255);
    const b = (base & 255);
    const shade = (f) => {
      const cr = Math.max(0, Math.min(255, Math.round(r * f)));
      const cg = Math.max(0, Math.min(255, Math.round(g * f)));
      const cb = Math.max(0, Math.min(255, Math.round(b * f)));
      return (cr << 16) | (cg << 8) | cb;
    };
    const presets = {
      concrete: { f: 0.95, opacity: 0.42, roughness: 0.9, metalness: 0.05 },
      brick: { f: 0.8, opacity: 0.38, roughness: 0.85, metalness: 0.02 },
      glass: { f: 1.25, opacity: 0.18, roughness: 0.15, metalness: 0.4 },
      wood: { f: 0.7, opacity: 0.36, roughness: 0.75, metalness: 0.0 },
      drywall: { f: 1.05, opacity: 0.32, roughness: 0.7, metalness: 0.05 },
      metal: { f: 1.15, opacity: 0.45, roughness: 0.35, metalness: 0.8 }
    };
    const key = presets[kind] ? kind : "concrete";
    const p = presets[key];
    const cacheKey = "wall-" + key;
    if (!this.materials[cacheKey]) {
      this.materials[cacheKey] = new THREE.MeshStandardMaterial({
        color: shade(p.f),
        transparent: true,
        opacity: p.opacity,
        depthWrite: false,
        side: THREE.DoubleSide,
        roughness: p.roughness,
        metalness: p.metalness
      });
    }
    return this.materials[cacheKey];
  },

  wallGeometryData(vertices, wall) {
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

    if (normalLength > 1e-9 && THREE) {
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

      const tris = THREE.ShapeUtils.triangulateShape(contour, []);
      const thicknessMap = { concrete: 0.18, brick: 0.12, glass: 0.02, wood: 0.08, drywall: 0.1, metal: 0.06 };
      const wallKind = String((wall && (wall.material || wall.type || wall.kind)) || "").toLowerCase();
      const th = thicknessMap[wallKind] != null ? thicknessMap[wallKind] : 0.12;
      const hnx = (nx * th) / 2;
      const hny = (ny * th) / 2;
      const hnz = (nz * th) / 2;
      const pushTri = (a, b, c) => {
        if (!a || !b || !c) return;
        fan.push(
          a[0], a[1], a[2],
          b[0], b[1], b[2],
          c[0], c[1], c[2]
        );
      };
      const offsetPt = (p, s) => [p[0] + hnx * s, p[1] + hny * s, p[2] + hnz * s];
      tris.forEach(([a, b, c]) => {
        const pa = points[a];
        const pb = points[b];
        const pc = points[c];
        if (!pa || !pb || !pc) return;
        pushTri(offsetPt(pa, 1), offsetPt(pb, 1), offsetPt(pc, 1));
        pushTri(offsetPt(pa, -1), offsetPt(pc, -1), offsetPt(pb, -1));
      });
      for (let i = 0; i < count; i += 1) {
        const p0 = points[i];
        const p1 = points[(i + 1) % count];
        const f0 = offsetPt(p0, 1);
        const f1 = offsetPt(p1, 1);
        const b0 = offsetPt(p0, -1);
        const b1 = offsetPt(p1, -1);
        pushTri(f0, b0, b1);
        pushTri(f0, b1, f1);
      }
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
    if (!THREE || !this.world) return;
    const seen = new Set();

    walls.forEach((wall) => {
      const vertices = wall.vertices || [];
      if (vertices.length < 3) return;
      seen.add(wall.id);
      const { fan, edges } = this.wallGeometryData(vertices, wall);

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
        entry.fan = fan.slice();
        entry.mesh = new THREE.Mesh(entry.geometry, this.wallMaterialFor(wall));
        entry.wallMaterialKey = wall.material || wall.type || wall.kind || "";

        entry.mesh.userData.wallId = wall.id;
        entry.edgeGeometry = this.trackGeometry(new THREE.EdgesGeometry(entry.geometry, 15));
        entry.edge = new THREE.LineSegments(entry.edgeGeometry, this.materials.wallEdge);

        entry.label = new this.CSS2DObject(makeLabelEl("", "wall"));
        entry.count = vertices.length;
        this.world.add(entry.mesh);
        this.world.add(entry.edge);
        this.world.add(entry.label);
      } else if (!entry.fan || entry.fan.length !== fan.length || fan.some((value, i) => value !== entry.fan[i])) {
        entry.geometry.attributes.position.array.set(fan);
        entry.geometry.attributes.position.needsUpdate = true;
        entry.geometry.computeVertexNormals();
        entry.fan = fan.slice();
        if (entry.mesh) entry.mesh.material = this.wallMaterialFor(wall);
        const oldEdgeGeometry = entry.edgeGeometry;
        entry.edgeGeometry = this.trackGeometry(new THREE.EdgesGeometry(entry.geometry, 15));
        if (entry.edge) entry.edge.geometry = entry.edgeGeometry;
        if (oldEdgeGeometry && oldEdgeGeometry !== entry.edgeGeometry) this.releaseGeometry(oldEdgeGeometry);
      }

      if (entry.label) {
        const wallTopZ = Math.max(...vertices.map((v) => Number(v[2]) || 0));
        const cx = vertices.reduce((s, v) => s + (Number(v[0]) || 0), 0) / vertices.length;
        const cy = vertices.reduce((s, v) => s + (Number(v[1]) || 0), 0) / vertices.length;
        // Top-outer edge placement: move toward the outer end of the wall
        // (vertex farthest from the scene centre) and outward along the wall
        // normal, instead of clustering at the centroid/corner intersection.
        const centerX = this.currentBounds ? this.currentBounds.cx : cx;
        const centerY = this.currentBounds ? this.currentBounds.cy : cy;
        let outer = vertices[0];
        let outerDist = -1;
        vertices.forEach((v) => {
          const dx = (Number(v[0]) || 0) - centerX;
          const dy = (Number(v[1]) || 0) - centerY;
          const dist = dx * dx + dy * dy;
          if (dist > outerDist) {
            outerDist = dist;
            outer = v;
          }
        });
        const outerX = Number(outer[0]) || 0;
        const outerY = Number(outer[1]) || 0;
        let dirX = outerX - cx;
        let dirY = outerY - cy;
        const dirLen = Math.hypot(dirX, dirY);
        if (dirLen > 1e-6) {
          dirX /= dirLen;
          dirY /= dirLen;
        } else {
          dirX = 1;
          dirY = 0;
        }
        let labelX = cx + (outerX - cx) * 0.65;
        let labelY = cy + (outerY - cy) * 0.65;
        let normalX = -dirY;
        let normalY = dirX;
        if ((labelX - centerX) * normalX + (labelY - centerY) * normalY < 0) {
          normalX = -normalX;
          normalY = -normalY;
        }
        labelX += normalX * 0.35;
        labelY += normalY * 0.35;
        entry.label.position.set(labelX, labelY, wallTopZ + 0.35);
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
    this.wallMeshes = [];
    this.walls.forEach((entry) => {
      if (entry.mesh) {
        if (entry.mesh.userData.wallId == null) {
          const found = walls.find((w) => w.id != null && this.walls.get(w.id) === entry);
          if (found) entry.mesh.userData.wallId = found.id;
        }
        this.wallMeshes.push(entry.mesh);
      }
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

  syncPaths(paths, boundsArg) {
    const THREE = this.THREE;
    if (!this.world || !THREE) return;
    if (!this.pathHitMeshes) this.pathHitMeshes = [];
    this.pathHitMeshes.length = 0;
    if (!this.hitProxyMaterial) {
      this.hitProxyMaterial = new THREE.MeshBasicMaterial({ colorWrite: false, depthWrite: false, transparent: true });
    }
    const bounds = boundsArg || this.currentBounds || this.frameBounds(this.frame);
    const span = bounds.span || 10;
    const maxRadius = clamp(span * 0.0075, 0.015, 0.22);
    const gains = paths.map((path) => pathGainDb(path));
    const finiteGains = gains.filter((g) => g != null && Number.isFinite(g));
    const maxGain = finiteGains.length ? Math.max(...finiteGains) : null;
    const delays = paths.map((path) => pathDelayNs(path));
    const finiteDelays = delays.filter((d) => d != null && Number.isFinite(d));
    const maxDelay = finiteDelays.length ? Math.max(...finiteDelays, 0) : 0;
    const dopplers = paths.map((path) => pathDopplerHz(path));
    const finiteDopplers = dopplers.filter((d) => d != null && Number.isFinite(d));
    const maxAbsDoppler = finiteDopplers.length ? Math.max(...finiteDopplers.map((d) => Math.abs(d)), 0) : 0;
    const seen = new Set();
    const statTotal = paths.filter((path) => normalizePathKind(path.kind) === "statistical").length;
    let statSeen = 0;
    let visibleCount = 0;
    let totalCount = 0;

    paths.forEach((path, index) => {
      const points = path.points || [];
      if (points.length < 2) return;
      totalCount += 1;
      const kind = normalizePathKind(path.kind);
      const key = `${index}:${kind}`;
      seen.add(key);

      let positions;
      let isStatArc = false;
      if (kind === "statistical" && statTotal > 1) {
        positions = buildStatisticalArc(points, statSeen, statTotal);
        statSeen += 1;
        isStatArc = true;
      } else {
        positions = [];
        points.forEach((pt) => positions.push(Number(pt[0]) || 0, Number(pt[1]) || 0, Number(pt[2]) || 0));
      }

      const gain = gains[index];
      const relGain = gain != null && maxGain != null ? gain - maxGain : 0;
      const gatePass = gain == null || maxGain == null || relGain >= (this.dynamicRangeDb != null ? this.dynamicRangeDb : -40);
      if (gatePass) visibleCount += 1;
      const radius = maxRadius * clamp(Math.pow(10, relGain / 40), 0.18, 1);

      let colorHex;
      if (this.colorBy === "gain") {
        const t = clamp(1 + relGain / 60, 0, 1);
        colorHex = rampColorHex(THREE, [[0, 0x334155], [0.45, 0x2563eb], [0.75, 0x06b6d4], [1, 0xf59e0b]], t);
      } else if (this.colorBy === "delay") {
        const delay = delays[index];
        const t = delay != null && maxDelay > 0 ? clamp(delay / maxDelay, 0, 1) : 0;
        colorHex = rampColorHex(THREE, [[0, 0x22d3ee], [0.5, 0xa78bfa], [1, 0xfb923c]], t);
      } else if (this.colorBy === "doppler") {
        const fd = dopplers[index] || 0;
        const t = maxAbsDoppler > 0 ? clamp(fd / maxAbsDoppler, -1, 1) : 0;
        colorHex = rampColorHex(THREE, [[0, 0x3b82f6], [0.5, 0x22d3ee], [1, 0xfb923c]], (t + 1) / 2);
      } else {
        colorHex = pathColor3d(kind);
      }

      const vectorPoints = [];
      for (let i = 0; i < positions.length; i += 3) {
        vectorPoints.push(new THREE.Vector3(positions[i], positions[i + 1], positions[i + 2]));
      }

      const signature = [kind, colorHex, radius.toFixed(5), this.colorBy || "kind", positions.join(",")].join("|");
      let entry = this.paths.get(key);
      if (!entry) {
        entry = { group: null, material: null, geometries: [], glyphs: [], signature: null, positions: null, count: 0 };
        this.paths.set(key, entry);
      }

      if (entry.signature !== signature) {
        this.disposePath(entry);
        entry.group = new THREE.Group();
        entry.material = new THREE.MeshStandardMaterial({
          color: colorHex,
          emissive: colorHex,
          emissiveIntensity: 0.38,
          roughness: 0.35,
          metalness: 0.05,
          transparent: true,
          opacity: kind === "los" ? 0.96 : 0.88
        });
        entry.hitMeshes = [];
        const addTube = (curve) => {
          const geometry = this.trackGeometry(new THREE.TubeGeometry(curve, isStatArc ? 32 : 1, radius, 8, false));
          entry.geometries.push(geometry);
          const tubeMesh = new THREE.Mesh(geometry, entry.material);
          tubeMesh.userData.pathKey = key;
          tubeMesh.userData.pathKind = kind;
          entry.group.add(tubeMesh);
          const hitRadius = radius * 4 + span * 0.004;
          const hitGeometry = this.trackGeometry(new THREE.TubeGeometry(curve, isStatArc ? 32 : 1, hitRadius, 8, false));
          entry.geometries.push(hitGeometry);
          const hitMesh = new THREE.Mesh(hitGeometry, this.hitProxyMaterial);
          hitMesh.userData.pathKey = key;
          hitMesh.userData.pathKind = kind;
          hitMesh.renderOrder = 999;
          entry.group.add(hitMesh);
          if (!entry.hitMeshes) entry.hitMeshes = [];
          entry.hitMeshes.push(hitMesh);
        };
        if (isStatArc) {
          if (vectorPoints.length >= 2) addTube(new THREE.CatmullRomCurve3(vectorPoints, false));
        } else {
          for (let i = 0; i < vectorPoints.length - 1; i += 1) {
            if (vectorPoints[i].distanceTo(vectorPoints[i + 1]) > 1e-9) {
              addTube(new THREE.LineCurve3(vectorPoints[i], vectorPoints[i + 1]));
            }
          }
        }
        if (kind !== "statistical" && kind !== "los" && this.glyphGeometries && this.glyphMaterials) {
          const glyphGeometry = this.glyphGeometries[kind];
          const glyphMaterial = this.glyphMaterials[kind];
          if (glyphGeometry && glyphMaterial) {
            const glyphScale = Math.max(radius * 2.6, span * 0.022);
            for (let i = 1; i < points.length - 1; i += 1) {
              const glyph = new THREE.Mesh(glyphGeometry, glyphMaterial);
              glyph.userData.pathKey = key;
              glyph.userData.pathKind = kind;
              glyph.position.set(Number(points[i][0]) || 0, Number(points[i][1]) || 0, Number(points[i][2]) || 0);
              glyph.scale.setScalar(kind === "transmission" ? glyphScale * 0.85 : glyphScale);
              if (kind === "diffraction") glyph.rotation.set(0.6, 0.4, 0.2);
              entry.glyphs.push(glyph);
              entry.group.add(glyph);
            }
          }
        }
        entry.signature = signature;
        entry.pathData = path;
        entry.path = path;
        entry.kind = kind;
        entry.pathKey = key;
        entry.baseOpacity = kind === "los" ? 0.96 : 0.88;
        entry.positions = positions.slice();
        entry.count = vectorPoints.length;
        this.world.add(entry.group);
      }
      entry.pathData = path;
      entry.path = path;
      entry.kind = kind;
      entry.pathKey = key;
      if (entry.group) entry.group.visible = gatePass;
      entry.visible = gatePass;
      if (gatePass && entry.hitMeshes) {
        for (let hi = 0; hi < entry.hitMeshes.length; hi += 1) this.pathHitMeshes.push(entry.hitMeshes[hi]);
      }
    });

    this.paths.forEach((entry, key) => {
      if (seen.has(key)) return;
      this.disposePath(entry);
      this.paths.delete(key);
    });
    this.visiblePathCount = visibleCount;
    this.totalPathCount = totalCount;
    this.reconcileHoveredPath();
  },

  disposePath(entry) {
    if (!entry) return;
    if (entry.group && this.world) this.world.remove(entry.group);
    if (entry.line && this.world) this.world.remove(entry.line);
    (entry.geometries || []).forEach((geometry) => this.releaseGeometry(geometry));
    if (entry.geometry) this.releaseGeometry(entry.geometry);
    if (entry.material) {
      entry.material.dispose();
      entry.material = null;
    }
    entry.group = null;
    entry.line = null;
    entry.geometry = null;
    entry.geometries = [];
    entry.glyphs = [];
    entry.hitMeshes = [];
    entry.count = 0;
    entry.positions = null;
    entry.signature = null;
  },

  syncNodes(nodes, bounds) {
    const THREE = this.THREE;
    if (!THREE || !this.world) return;
    const seen = new Set();
    this.nodeOrder = nodes.filter((node) => node.pos).map((node) => node.id);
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
        entry.sphere.userData = { kind: "node", nodeId: node.id, id: node.id };
        entry.stem.userData = { kind: "node", nodeId: node.id, id: node.id };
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
      let x = Number(node.pos[0]) || 0;
      let y = Number(node.pos[1]) || 0;
      let z = Number(node.pos[2]) || 0;
      const drag = this.dragState;
      if (drag && drag.active && drag.id === node.id && drag.currentPos) {
        x = Number(drag.currentPos[0]) || 0;
        y = Number(drag.currentPos[1]) || 0;
        z = Number(drag.currentPos[2]) || 0;
      }
      entry.nodeId = node.id;
      entry.id = node.id;
      entry.type = type;
      entry.pos = [x, y, z];
      entry.radius = radius;
      if (entry.sphere) {
        entry.sphere.userData.nodeId = node.id;
        entry.sphere.userData.id = node.id;
      }
      entry.sphere.position.set(x, y, z);
      entry.sphere.scale.setScalar(radius);

      if (!entry.ring) {
        if (!this.ringGeometry) this.ringGeometry = this.trackGeometry(new THREE.RingGeometry(0.85, 1, 48));
        entry.ring = new THREE.Mesh(this.ringGeometry, this.materials[type]);
        entry.ring.userData = { kind: "ground-ring", nodeId: node.id, id: node.id };
        if (entry.group) entry.group.add(entry.ring);
      }
      entry.ring.material = this.materials[type];
      entry.ring.position.set(x, y, 0.01);
      entry.ring.scale.setScalar(Math.max(radius * 1.7, 0.001));
      if (entry.ring.userData) {
        entry.ring.userData.nodeId = node.id;
        entry.ring.userData.id = node.id;
      }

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
    if (this.selectedNodeId != null && !seen.has(this.selectedNodeId)) this.selectedNodeId = null;
    this.updateZHandle();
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
    if (this.el && this.onStageKeyDown) this.el.removeEventListener("keydown", this.onStageKeyDown);
    if (this.el && this.onChronosCamera) this.el.removeEventListener("chronos:camera", this.onChronosCamera);
    this.onChronosCamera = null;
    if (this.el && this.onChronosLayer) this.el.removeEventListener("chronos:layer", this.onChronosLayer);
    this.onChronosLayer = null;
    if (typeof window !== "undefined" && this.onChronosPdpHover) window.removeEventListener("chronos:pdp-hover", this.onChronosPdpHover);
    this.onChronosPdpHover = null;
    this.cancelCameraTween();
    if (this.renderer && this.renderer.domElement && this.onCanvasPointerDown) {
      this.renderer.domElement.removeEventListener("pointerdown", this.onCanvasPointerDown);
    }
    if (this.renderer && this.renderer.domElement && this.onCanvasPointerMove) {
      this.renderer.domElement.removeEventListener("pointermove", this.onCanvasPointerMove);
    }
    if (this.renderer && this.renderer.domElement && this.onCanvasPointerUp) {
      this.renderer.domElement.removeEventListener("pointerup", this.onCanvasPointerUp);
    }
    if (this.renderer && this.renderer.domElement && this.onCanvasPointerCancel) {
      this.renderer.domElement.removeEventListener("pointercancel", this.onCanvasPointerCancel);
    }
    if (this.renderer && this.renderer.domElement && this.onCanvasPointerLeave) {
      this.renderer.domElement.removeEventListener("pointerleave", this.onCanvasPointerLeave);
    }
    this.onCanvasPointerLeave = null;
    this.wallDownValid = false;
    this.wallDownPendingId = null;
    this.wallDownPointerId = null;
    this.pathHitMeshes = [];
    this.wallMeshes = [];
    if (this.hitProxyMaterial) {
      this.hitProxyMaterial.dispose();
      this.hitProxyMaterial = null;
    }
    this.heatWallSegs = null;
    this.heatTxFlat = null;
    this.heatPlane = null;
    this.heatHitPoint = null;
    if (this.hoverCardEl && this.hoverCardEl.parentNode) {
      this.hoverCardEl.parentNode.removeChild(this.hoverCardEl);
    }
    this.hoverCardEl = null;
    this.hoverCardRows = null;
    this.hoverCardKey = null;
    this.heatProbeEl = null;
    if (this.renderer && this.renderer.domElement && this.onCanvasWheel) {
      this.renderer.domElement.removeEventListener("wheel", this.onCanvasWheel);
    }
    if (this.craftControlsEl && this.craftControlsEl.parentNode) {
      this.craftControlsEl.parentNode.removeChild(this.craftControlsEl);
    }
    this.craftControlsEl = null;
    this.colorBySelect = null;
    this.dynamicRangeInput = null;
    this.dynamicRangeValueEl = null;
    if (this.pathReadoutEl && this.pathReadoutEl.parentNode) {
      this.pathReadoutEl.parentNode.removeChild(this.pathReadoutEl);
    }
    this.pathReadoutEl = null;
    if (this.heatmapLegendEl && this.heatmapLegendEl.parentNode) {
      this.heatmapLegendEl.parentNode.removeChild(this.heatmapLegendEl);
    }
    this.heatmapLegendEl = null;
    this.heatmapLegendCanvas = null;
    this.heatmapPeakEl = null;
    this.heatmapFloorEl = null;
    if (this.hoverReadoutEl && this.hoverReadoutEl.parentNode) {
      this.hoverReadoutEl.parentNode.removeChild(this.hoverReadoutEl);
    }
    this.hoverReadoutEl = null;
    if (this.zHandle) {
      if (this.world) this.world.remove(this.zHandle);
      this.releaseGeometry(this.zHandle.geometry);
      this.zHandle = null;
    }
    if (this.zStem) {
      if (this.world) this.world.remove(this.zStem);
      this.releaseGeometry(this.zStem.geometry);
      this.zStem = null;
    }
    this.hoveredPathKey = null;
    this.dragState = null;
    this.selectedNodeId = null;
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
    if (this.heatmapTexture) {
      this.heatmapTexture.dispose();
      this.heatmapTexture = null;
    }
    this.heatmapData = null;
    this.heatmapLut = null;
    if (this.heatmapMesh) {
      if (this.world) this.world.remove(this.heatmapMesh);
      if (this.heatmapMesh.geometry) this.releaseGeometry(this.heatmapMesh.geometry);
      this.heatmapMesh = null;
    }
    if (this.pulseMesh) {
      if (this.pulseGroup) this.pulseGroup.remove(this.pulseMesh);
      else if (this.world) this.world.remove(this.pulseMesh);
      if (this.pulseMesh.geometry) this.releaseGeometry(this.pulseMesh.geometry);
      this.pulseMesh = null;
    }
    if (this.txRings && this.txRings.length) {
      this.txRings.forEach((r) => {
        if (r.group && this.pulseGroup) this.pulseGroup.remove(r.group);
        else if (r.mesh && this.pulseGroup) this.pulseGroup.remove(r.mesh);
        if (r.geometry) this.releaseGeometry(r.geometry);
        if (r.material) r.material.dispose();
      });
      this.txRings = [];
    }
    if (this.pulseGroup) {
      if (this.world) this.world.remove(this.pulseGroup);
      this.pulseGroup = null;
    }
    if (this.ringGeometry) {
      this.releaseGeometry(this.ringGeometry);
      this.ringGeometry = null;
    }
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

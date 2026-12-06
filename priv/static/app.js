(() => {
  "use strict";

  const COLORS = {
    background: "#0b0f14",
    grid: "rgba(148, 163, 184, 0.09)",
    gridStrong: "rgba(148, 163, 184, 0.18)",
    wallFill: "rgba(148, 163, 184, 0.22)",
    wallStroke: "rgba(203, 213, 225, 0.85)",
    los: "#22d3ee",
    reflection: "#fb923c",
    diffraction: "#a78bfa",
    transmission: "#f472b6",
    tx: "#22d3ee",
    rx: "#fb923c",
    text: "#cbd5e1",
    muted: "#64748b",
    panel: "#0f172a"
  };

  const clamp = (value, min, max) => Math.min(Math.max(value, min), max);

  function niceStep(span, scale, targetPx) {
    const raw = Math.max(targetPx / Math.max(scale, 1e-6), 1e-6);
    const power = Math.pow(10, Math.floor(Math.log10(raw)));
    const candidates = [1, 2, 5, 10].map((multiplier) => multiplier * power);
    return candidates.find((candidate) => candidate >= raw) || 10 * power;
  }

  function formatNumber(value) {
    if (value === null || value === undefined || Number.isNaN(Number(value))) return "—";
    const number = Number(value);
    if (Math.abs(number) >= 1000) return number.toFixed(0);
    if (Math.abs(number) >= 10) return number.toFixed(1);
    return number.toFixed(2);
  }

  // Drag editing (#34). These constants mirror Chronos.SceneEdit server-side.
  // Hit radius is in CSS pixels; the canvas transform scales by DPR, so the
  // effective device-pixel radius is HIT_RADIUS_PX * dpr (DPR-scaled).
  const HIT_RADIUS_PX = 12;
  const DRAG_BOUNDS_MARGIN = 0.25;
  const MIN_WALL_EDGE = 0.1;

  function dist2(ax, ay, bx, by) {
    const dx = ax - bx;
    const dy = ay - by;
    return dx * dx + dy * dy;
  }

  function pointSegmentDistance(px, py, ax, ay, bx, by) {
    const abx = bx - ax;
    const aby = by - ay;
    const len2 = abx * abx + aby * aby;
    const t = len2 > 0 ? clamp(((px - ax) * abx + (py - ay) * aby) / len2, 0, 1) : 0;
    return Math.sqrt(dist2(px, py, ax + abx * t, ay + aby * t));
  }

  function snapValue(value, step) {
    return Math.round(value / step) * step;
  }

  // Height-aware 2D cues (#35, design "Rendering mode"): z is encoded in node
  // size/color and wall labels — no 3D, no new dependency. z is clamped to the
  // panel's -5..+5 m editing range for the visual encoding only.
  const Z_VISUAL_RANGE = 5;
  function mixHex(hexA, hexB, t) {
    const a = parseInt(hexA.slice(1), 16);
    const b = parseInt(hexB.slice(1), 16);
    const channel = (shift) => {
      const from = (a >> shift) & 0xff;
      const to = (b >> shift) & 0xff;
      return Math.round(from + (to - from) * t);
    };
    return `rgb(${channel(16)}, ${channel(8)}, ${channel(0)})`;
  }
  // Higher nodes lighten toward white; lower nodes darken toward the
  // background. The tx/rx hue is preserved so type stays readable.
  function heightColor(base, z) {
    const t = clamp(z / Z_VISUAL_RANGE, -1, 1);
    return t >= 0 ? mixHex(base, "#ffffff", t * 0.55) : mixHex(base, COLORS.background, -t * 0.55);
  }
  function nodeRadius(z) {
    return clamp(6 + z * 0.8, 3, 10);
  }
  function meanZ(vertices) {
    const list = vertices || [];
    if (!list.length) return 0;
    return list.reduce((sum, v) => sum + (Number(v[2]) || 0), 0) / list.length;
  }

  function zRange(frame) {
    let minZ = 0;
    let maxZ = 0;
    if (!frame) return { minZ, maxZ };
    (frame.nodes || []).forEach((node) => {
      if (!node.pos) return;
      const z = Number(node.pos[2]) || 0;
      if (z < minZ) minZ = z;
      if (z > maxZ) maxZ = z;
    });
    (frame.walls || []).forEach((wall) => {
      (wall.vertices || []).forEach((v) => {
        const z = Number(v[2]) || 0;
        if (z < minZ) minZ = z;
        if (z > maxZ) maxZ = z;
      });
    });
    return { minZ, maxZ };
  }
  // Isometric view (#71): a standard 2:1 isometric projection of the floor
  // plane with the z axis as a vertical screen offset. No dependency.
  //
  //   sx = cx + (x - y) * s
  //   sy = cy + (x + y) * s / 2 - z * s
  //
  // The exact inverse on the z = 0 floor plane (drag editing stays in XY per
  // ADR 0002):
  //
  //   u = (sx - cx) / s = x - y
  //   v = 2 * (sy - cy) / s = x + y
  //   x = (u + v) / 2, y = (v - u) / 2
  //
  // So unproject(project([x, y, 0])) === [x, y] up to floating-point rounding,
  // and pointer drags in isometric mode edit the same world coordinates.
  function isoProject(x, y, z, cx, cy, scale) {
    return [cx + (x - y) * scale, cy + ((x + y) * scale) / 2 - z * scale];
  }

  function isoUnproject(px, py, cx, cy, scale) {
    const u = (px - cx) / scale;
    const v = (2 * (py - cy)) / scale;
    return [(u + v) / 2, (v - u) / 2];
  }

  // Painter's-algorithm depth along the isometric (1, 1, 1) view axis:
  // larger means nearer the camera, so elements sort ascending (far to
  // near). Centroid = mean of the element's world-space vertices.
  function centroidDepth(points) {
    const list = points || [];
    if (!list.length) return 0;
    const sum = list.reduce(
      (total, point) =>
        total + (Number(point[0]) || 0) + (Number(point[1]) || 0) + (Number(point[2]) || 0),
      0
    );
    return sum / list.length;
  }

  // Deterministic tie-break for equal depths: kind, then id, then index, so
  // repeated frames draw in exactly the same order.
  const ISO_KIND_ORDER = { wall: 0, path: 1, node: 2 };

  function compareIsoItems(a, b) {
    if (a.depth !== b.depth) return a.depth - b.depth;
    if (a.kind !== b.kind) return ISO_KIND_ORDER[a.kind] - ISO_KIND_ORDER[b.kind];
    if (a.id !== b.id) return a.id < b.id ? -1 : 1;
    return a.index - b.index;
  }

  // --- 3D scene helpers (#72) ---------------------------------------------
  // three.js has been WebGL2-only since r163, so the ThreeScene hook gates on
  // this check and leaves the Canvas 2D renderer as the fallback. This is the
  // same tiny probe three's examples/jsm/capabilities/WebGL.js performs.
  function isWebGL2Available() {
    try {
      const canvas = document.createElement("canvas");
      const context = window.WebGL2RenderingContext ? canvas.getContext("webgl2") : null;
      // Release the probe context immediately; browsers cap live WebGL contexts.
      if (context) {
        const lose = context.getExtension("WEBGL_lose_context");
        if (lose) lose.loseContext();
      }
      return Boolean(window.WebGL2RenderingContext && context);
    } catch (_error) {
      return false;
    }
  }

  // Palette mirrored from COLORS above (three wants numeric hex). The path
  // hues are the 2D semantics: LOS cyan, reflection orange, diffraction
  // violet, transmission pink.
  const SCENE3D_COLORS = {
    background: 0x0b0f14,
    grid: 0x1e293b,
    gridStrong: 0x334155,
    wall: 0x94a3b8,
    wallEdge: 0xcbd5e1,
    tx: 0x22d3ee,
    rx: 0xfb923c,
    los: 0x22d3ee,
    reflection: 0xfb923c,
    diffraction: 0xa78bfa,
    transmission: 0xf472b6
  };

  function pathColor3d(kind) {
    if (kind === "reflection") return SCENE3D_COLORS.reflection;
    if (kind === "diffraction") return SCENE3D_COLORS.diffraction;
    if (kind === "transmission") return SCENE3D_COLORS.transmission;
    return SCENE3D_COLORS.los;
  }

  // Same 1/2/5 grid step family as niceStep, but scale-free: pick the step
  // that keeps roughly ten cells across the scene.
  function gridStepFor(span) {
    const raw = Math.max(span, 1e-6) / 10;
    const power = Math.pow(10, Math.floor(Math.log10(raw)));
    const candidates = [1, 2, 5, 10].map((multiplier) => multiplier * power);
    return candidates.find((candidate) => candidate >= raw) || 10 * power;
  }
  function clampAxis(value, lo, hi) {
    // lo > hi means the entity is wider than the clamp range; hold it still.
    return lo > hi ? 0 : clamp(value, lo, hi);
  }

  // Push a moved wall vertex away from its cyclic neighbours so no edge
  // collapses below MIN_WALL_EDGE. `vertices` are [x, y, z] arrays.
  function guardWallVertex(x, y, vertices, index) {
    const count = vertices.length;
    if (count < 2) return [x, y];
    const neighbours = [(index - 1 + count) % count, (index + 1) % count];
    neighbours.forEach((neighbour) => {
      const ax = vertices[neighbour][0];
      const ay = vertices[neighbour][1];
      let dx = x - ax;
      let dy = y - ay;
      let distance = Math.hypot(dx, dy);
      if (distance < MIN_WALL_EDGE) {
        if (distance < 1e-9) {
          dx = 1;
          dy = 0;
          distance = 1;
        }
        x = ax + (dx / distance) * MIN_WALL_EDGE;
        y = ay + (dy / distance) * MIN_WALL_EDGE;
      }
    });
    return [x, y];
  }

  const SimCanvas = {
    mounted() {
      this.canvas = this.el.querySelector("canvas");
      this.ctx = this.canvas ? this.canvas.getContext("2d") : null;
      this.frame = null;
      this.raf = null;
      this.width = 1;
      this.height = 1;
      this.dpr = 1;
      this.view = null;
      this.drag = null;
      this.hover = null;
      this.hoverKey = "";
      this.dragPointer = null;
      this.snap = this.el.dataset.snap === "true";
      // Isometric view is opt-in (#71); the top-down projection stays the
      // default and the same code path when off.
      this.isometric = this.el.dataset.view === "isometric";

      this.scheduleDraw = this.scheduleDraw.bind(this);
      this.onResize = this.onResize.bind(this);
      this.onPointerDown = this.onPointerDown.bind(this);
      this.onPointerMove = this.onPointerMove.bind(this);
      this.onPointerUp = this.onPointerUp.bind(this);
      this.onPointerCancel = this.onPointerCancel.bind(this);
      this.onPointerLeave = this.onPointerLeave.bind(this);
      this.onLostPointerCapture = this.onLostPointerCapture.bind(this);
      this.onWindowBlur = this.onWindowBlur.bind(this);
      this.onKeyDown = this.onKeyDown.bind(this);
      this.observer = new ResizeObserver(this.onResize);
      this.observer.observe(this.el);

      this.handleEvent("sim_frame", (frame) => {
        this.frame = frame;
        this.scheduleDraw();
      });

      this.handleEvent("snap_state", ({ enabled }) => {
        this.snap = Boolean(enabled);
      });

      this.handleEvent("view_mode", ({ mode }) => {
        this.isometric = mode === "isometric";
        this.drag = null;
        this.hover = null;
        this.updateCanvasLabel();
        this.scheduleDraw();
      });

      if (this.canvas) {
        // Desktop mouse only (#34): touch/pen pointers are ignored.
        this.canvas.addEventListener("pointerdown", this.onPointerDown);
        this.canvas.addEventListener("pointermove", this.onPointerMove);
        this.canvas.addEventListener("pointerup", this.onPointerUp);
        this.canvas.addEventListener("pointercancel", this.onPointerCancel);
        this.canvas.addEventListener("pointerleave", this.onPointerLeave);
        this.canvas.addEventListener("lostpointercapture", this.onLostPointerCapture);
      }
      window.addEventListener("blur", this.onWindowBlur);
      window.addEventListener("keydown", this.onKeyDown);

      this.onResize();
    },

    // Keep the canvas's accessible name in sync with the active projection;
    // the container is phx-update="ignore", so the hook updates it directly.
    updateCanvasLabel() {
      if (!this.canvas) return;
      this.canvas.setAttribute(
        "aria-label",
        this.isometric
          ? "Isometric view of the simulated scene"
          : "Top-down view of the simulated scene"
      );
    },

    onResize() {
      if (!this.canvas) return;
      // Use the content box (clientWidth/Height) so the container's border and
      // padding do not feed back into the canvas size. The stylesheet keeps the
      // canvas at 100% x 100%, so no inline sizing is needed.
      const dpr = clamp(window.devicePixelRatio || 1, 1, 2.5);
      const width = Math.max(1, Math.round(this.el.clientWidth));
      const height = Math.max(1, Math.round(this.el.clientHeight));
      if (width === this.width && height === this.height && dpr === this.dpr) {
        this.scheduleDraw();
        return;
      }
      this.width = width;
      this.height = height;
      this.dpr = dpr;
      this.canvas.width = Math.round(width * dpr);
      this.canvas.height = Math.round(height * dpr);
      this.scheduleDraw();
    },

    scheduleDraw() {
      if (this.raf) return;
      this.raf = requestAnimationFrame(() => {
        this.raf = null;
        this.draw();
      });
    },

    draw() {
      const ctx = this.ctx;
      // Pause the 2D canvas while the 3D stage owns the scene (offsetParent
      // is null while an ancestor is hidden). The next view_mode/sim_frame
      // event redraws it when it becomes visible again.
      if (!ctx || !this.canvas || this.canvas.offsetParent === null) return;

      const { width: w, height: h, dpr } = this;
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, w, h);
      ctx.fillStyle = COLORS.background;
      ctx.fillRect(0, 0, w, h);

      const frame = this.frame;

      if (!frame) {
        this.view = null;
        this.drawPlaceholder(ctx, w, h, "Waiting for the first simulation frame…");
        return;
      }

      const view = this.computeView(frame, w, h);
      this.view = view;

      // While dragging, overlay the local preview on the latest frame. No
      // server round-trip happens per move; paths stay stale until release.
      let nodes = frame.nodes || [];
      let walls = frame.walls || [];
      const preview = this.drag && this.drag.preview;
      if (preview) {
        if (preview.kind === "node") {
          nodes = nodes.map((node) =>
            node.id === preview.id
              ? { ...node, pos: [preview.pos[0], preview.pos[1], node.pos[2]] }
              : node
          );
        } else {
          walls = walls.map((wall) =>
            wall.id === preview.id ? { ...wall, vertices: preview.vertices } : wall
          );
        }
      }

      this.drawGrid(ctx, { w, h, ...view });
      if (view.isometric) {
        // One painter's-algorithm pass across walls, paths, and nodes so
        // nearer elements occlude farther ones in the isometric view.
        this.drawIsoScene(ctx, { nodes, walls, paths: frame.paths || [] }, view.project);
      } else {
        this.drawWalls(ctx, walls, view.project);
        this.drawPaths(ctx, frame.paths || [], view.project);
        this.drawNodes(ctx, nodes, view.project);
      }
      if (this.hover) this.drawHover(ctx, view);
      if (this.drag && this.drag.preview) this.drawDragCue(ctx);
      this.drawScaleBar(ctx, { w, h, ...view });
    },

    // Shared world<->screen transform, also used for hit-testing and drags.
    computeView(frame, w, h) {
      const bounds = frame.bounds || { min: [-5, -5], max: [5, 5] };
      const minX = Number(bounds.min[0]);
      const minY = Number(bounds.min[1]);
      const maxX = Number(bounds.max[0]);
      const maxY = Number(bounds.max[1]);
      const spanX = Math.max(maxX - minX, 1e-6);
      const spanY = Math.max(maxY - minY, 1e-6);
      const pad = Math.min(32, Math.max(16, Math.min(w, h) * 0.05));
      const midX = (minX + maxX) / 2;
      const midY = (minY + maxY) / 2;

      if (this.isometric) {
        // Fit both the z = 0 floor diamond (height span / 2) and any elevated
        // or recessed geometry (minZ..maxZ) inside the padded viewport.
        const { minZ, maxZ } = zRange(frame);
        const span = Math.max(spanX + spanY, 1e-6);
        const isoHeight = Math.max(span / 2 + (maxZ - minZ), 1e-6);
        const scale = Math.max(
          Math.min((w - pad * 2) / span, (h - pad * 2) / isoHeight),
          1e-6
        );
        const cx = w / 2;
        const cy = h / 2 + ((maxZ + minZ) * scale) / 2;

        const project = ([x, y, z]) =>
          isoProject(Number(x) - midX, Number(y) - midY, Number(z) || 0, cx, cy, scale);
        // Exact inverse of `project` on the z = 0 floor plane, so pointer
        // drags in isometric mode edit the same world coordinates.
        const unproject = (px, py) => {
          const [dx, dy] = isoUnproject(px, py, cx, cy, scale);
          return [midX + dx, midY + dy];
        };
        // Same spacing the grid is drawn with, so snapping lands on grid lines.
        const gridStep = niceStep(Math.max(spanX, spanY), scale, 56);

        return {
          bounds,
          minX,
          minY,
          maxX,
          maxY,
          scale,
          project,
          unproject,
          gridStep,
          isometric: true
        };
      }

      const scale = Math.min((w - pad * 2) / spanX, (h - pad * 2) / spanY);
      const originX = (w - spanX * scale) / 2;
      const originY = (h - spanY * scale) / 2;

      const project = ([x, y]) => [
        originX + (Number(x) - minX) * scale,
        h - originY - (Number(y) - minY) * scale
      ];
      const unproject = (px, py) => [
        minX + (px - originX) / scale,
        minY + (h - originY - py) / scale
      ];
      // Same spacing the grid is drawn with, so snapping lands on grid lines.
      const gridStep = niceStep(Math.max(spanX, spanY), scale, 56);

      return {
        bounds,
        minX,
        minY,
        maxX,
        maxY,
        scale,
        project,
        unproject,
        gridStep,
        isometric: false
      };
    },

    drawPlaceholder(ctx, w, h, message) {
      ctx.fillStyle = COLORS.muted;
      ctx.font = "500 13px ui-sans-serif, system-ui, sans-serif";
      ctx.textAlign = "center";
      ctx.textBaseline = "middle";
      ctx.fillText(message, w / 2, h / 2);
    },

    drawGrid(ctx, { w, h, minX, minY, maxX, maxY, scale, project, gridStep, isometric }) {
      const step =
        gridStep > 0 ? gridStep : niceStep(Math.max(maxX - minX, maxY - minY), scale, 56);
      const startX = Math.ceil(minX / step) * step;
      const startY = Math.ceil(minY / step) * step;

      const strokeVertical = (x) => {
        const [ax, ay] = isometric ? project([x, minY]) : [project([x, minY])[0], 0];
        const [bx, by] = isometric ? project([x, maxY]) : [ax, h];
        ctx.beginPath();
        ctx.moveTo(ax, ay);
        ctx.lineTo(bx, by);
        ctx.stroke();
      };

      const strokeHorizontal = (y) => {
        const [ax, ay] = isometric ? project([minX, y]) : [0, project([minX, y])[1]];
        const [bx, by] = isometric ? project([maxX, y]) : [w, ay];
        ctx.beginPath();
        ctx.moveTo(ax, ay);
        ctx.lineTo(bx, by);
        ctx.stroke();
      };

      ctx.save();
      ctx.lineWidth = 1;
      ctx.strokeStyle = COLORS.grid;

      for (let x = startX; x <= maxX + step * 0.001; x += step) strokeVertical(x);
      for (let y = startY; y <= maxY + step * 0.001; y += step) strokeHorizontal(y);

      // Axis lines at the world origin when it is visible.
      ctx.strokeStyle = COLORS.gridStrong;
      if (minX <= 0 && maxX >= 0) strokeVertical(0);
      if (minY <= 0 && maxY >= 0) strokeHorizontal(0);
      ctx.restore();
    },

    // Isometric floor grid: constant-x / constant-y world lines drawn as
    // projected segments so they follow the diamond instead of staying
    // axis-aligned on screen.
    drawIsoGrid(ctx, { minX, minY, maxX, maxY, project, gridStep }) {
      const step = gridStep > 0 ? gridStep : niceStep(Math.max(maxX - minX, maxY - minY), 1, 56);
      const startX = Math.ceil(minX / step) * step;
      const startY = Math.ceil(minY / step) * step;

      ctx.save();
      ctx.lineWidth = 1;
      ctx.strokeStyle = COLORS.grid;

      for (let x = startX; x <= maxX + step * 0.001; x += step) {
        const [ax, ay] = project([x, minY]);
        const [bx, by] = project([x, maxY]);
        ctx.beginPath();
        ctx.moveTo(ax, ay);
        ctx.lineTo(bx, by);
        ctx.stroke();
      }

      for (let y = startY; y <= maxY + step * 0.001; y += step) {
        const [ax, ay] = project([minX, y]);
        const [bx, by] = project([maxX, y]);
        ctx.beginPath();
        ctx.moveTo(ax, ay);
        ctx.lineTo(bx, by);
        ctx.stroke();
      }

      // Axis lines at the world origin when it is visible.
      ctx.strokeStyle = COLORS.gridStrong;
      if (minX <= 0 && maxX >= 0) {
        const [ax, ay] = project([0, minY]);
        const [bx, by] = project([0, maxY]);
        ctx.beginPath();
        ctx.moveTo(ax, ay);
        ctx.lineTo(bx, by);
        ctx.stroke();
      }
      if (minY <= 0 && maxY >= 0) {
        const [ax, ay] = project([minX, 0]);
        const [bx, by] = project([maxX, 0]);
        ctx.beginPath();
        ctx.moveTo(ax, ay);
        ctx.lineTo(bx, by);
        ctx.stroke();
      }
      ctx.restore();
    },

    drawWalls(ctx, walls, project) {
      walls.forEach((wall) => this.drawWall(ctx, wall, project));
    },

    drawWall(ctx, wall, project) {
      const vertices = (wall.vertices || []).map(project);
      if (vertices.length < 2) return;

      ctx.save();
      ctx.shadowColor = "rgba(148, 163, 184, 0.35)";
      ctx.shadowBlur = 8;

      ctx.beginPath();
      ctx.moveTo(vertices[0][0], vertices[0][1]);
      vertices.slice(1).forEach(([x, y]) => ctx.lineTo(x, y));
      ctx.closePath();
      ctx.fillStyle = COLORS.wallFill;
      ctx.fill();
      ctx.lineWidth = 3;
      ctx.strokeStyle = COLORS.wallStroke;
      ctx.stroke();

      const loss = wall.loss_db ?? wall.attenuation_db;
      const [x, y] = vertices[0];
      const material = wall.material ? `${wall.material} ` : "";
      const lossText = loss != null ? `${loss} dB · ` : "";
      // Wall labels carry material, effective reflection loss, and the
      // wall's reference height (mean vertex z) — height-aware 2D (#35).
      const zText = `z ${formatNumber(meanZ(wall.vertices))} m`;
      ctx.fillStyle = COLORS.muted;
      ctx.font = "500 10px ui-monospace, SFMono-Regular, monospace";
      ctx.fillText(`${material}${lossText}${zText}`, x + 4, y - 6);
      ctx.restore();
    },

    drawPaths(ctx, paths, project) {
      paths.forEach((path) => this.drawPath(ctx, path, project));
    },

    drawPath(ctx, path, project) {
      const points = (path.points || []).map(project);
      if (points.length < 2) return;

      const isReflection = path.kind === "reflection";
      const isDiffraction = path.kind === "diffraction";
      const isTransmission = path.kind === "transmission";

      ctx.save();
      ctx.lineCap = "round";
      ctx.lineJoin = "round";
      ctx.beginPath();
      ctx.moveTo(points[0][0], points[0][1]);
      points.slice(1).forEach(([x, y]) => ctx.lineTo(x, y));

      if (isReflection) {
        ctx.setLineDash([5, 4]);
        ctx.strokeStyle = COLORS.reflection;
        ctx.lineWidth = 1.4;
        ctx.globalAlpha = 0.85;
      } else if (isDiffraction) {
        ctx.setLineDash([8, 3]);
        ctx.strokeStyle = COLORS.diffraction;
        ctx.lineWidth = 1.4;
        ctx.globalAlpha = 0.85;
      } else if (isTransmission) {
        ctx.setLineDash([2, 3]);
        ctx.strokeStyle = COLORS.transmission;
        ctx.lineWidth = 1.6;
        ctx.globalAlpha = 0.9;
      } else {
        ctx.setLineDash([]);
        ctx.strokeStyle = COLORS.los;
        ctx.lineWidth = 1.8;
        ctx.globalAlpha = 0.95;
      }

      ctx.stroke();
      ctx.restore();
    },

    drawNodes(ctx, nodes, project) {
      nodes.forEach((node) => this.drawNode(ctx, node, project));
    },

    drawNode(ctx, node, project) {
      if (!node.pos) return;
      const [x, y] = project(node.pos);
      const z = Number(node.pos[2]) || 0;
      const base = node.type === "tx" ? COLORS.tx : node.type === "rx" ? COLORS.rx : COLORS.text;
      // Height cue (#35): size and lightness encode z; hue keeps tx/rx type.
      const color = heightColor(base, z);
      const radius = nodeRadius(z);

      ctx.save();
      ctx.beginPath();
      ctx.arc(x, y, radius + 3, 0, Math.PI * 2);
      ctx.fillStyle = `${base}22`;
      ctx.fill();

      ctx.beginPath();
      ctx.arc(x, y, radius, 0, Math.PI * 2);
      ctx.fillStyle = color;
      ctx.fill();
      ctx.lineWidth = 1.5;
      ctx.strokeStyle = COLORS.background;
      ctx.stroke();

      ctx.fillStyle = COLORS.text;
      ctx.font = "600 11px ui-monospace, SFMono-Regular, monospace";
      ctx.textAlign = "left";
      ctx.textBaseline = "middle";
      ctx.fillText(node.id, x + radius + 7, y);
      ctx.fillStyle = COLORS.muted;
      ctx.font = "500 9px ui-monospace, SFMono-Regular, monospace";
      ctx.fillText(`z ${formatNumber(z)} m`, x + radius + 7, y + 12);
      ctx.restore();
    },
    // Isometric painter's-algorithm pass (#71): one flat list of walls,
    // paths, and nodes, each with its world-space centroid depth, sorted far
    // to near and drawn in that order. Ties break deterministically so
    // repeated frames are stable.
    drawIsoScene(ctx, { nodes, walls, paths }, project) {
      const items = [];

      walls.forEach((wall, index) => {
        items.push({
          kind: "wall",
          id: String(wall.id ?? ""),
          index,
          depth: centroidDepth(wall.vertices),
          element: wall
        });
      });

      paths.forEach((path, index) => {
        items.push({
          kind: "path",
          id: String(path.kind ?? "path"),
          index,
          depth: centroidDepth(path.points),
          element: path
        });
      });

      nodes.forEach((node, index) => {
        if (!node.pos) return;
        items.push({
          kind: "node",
          id: String(node.id ?? ""),
          index,
          depth: centroidDepth([node.pos]),
          element: node
        });
      });

      items.sort(compareIsoItems);

      items.forEach((item) => {
        if (item.kind === "wall") this.drawWall(ctx, item.element, project);
        else if (item.kind === "path") this.drawPath(ctx, item.element, project);
        else this.drawNode(ctx, item.element, project);
      });
    },

    // Hover feedback (#72 craft pass): a dashed halo around the entity the
    // pointer would grab, drawn in the same projection as the scene.
    drawHover(ctx, view) {
      const hit = this.hover;
      const frame = this.frame;
      if (!hit || !frame) return;

      ctx.save();
      ctx.strokeStyle = "rgba(34, 211, 238, 0.85)";
      ctx.lineWidth = 1.5;
      ctx.setLineDash([4, 3]);

      if (hit.kind === "node") {
        const node = (frame.nodes || []).find((item) => item.id === hit.id);
        if (node && node.pos) {
          const [x, y] = view.project(node.pos);
          ctx.beginPath();
          ctx.arc(x, y, nodeRadius(Number(node.pos[2]) || 0) + 6, 0, Math.PI * 2);
          ctx.stroke();
        }
      } else if (hit.kind === "wall_vertex") {
        const wall = (frame.walls || []).find((item) => item.id === hit.id);
        const vertex = wall && wall.vertices ? wall.vertices[hit.index] : null;
        if (vertex) {
          const [x, y] = view.project(vertex);
          ctx.beginPath();
          ctx.arc(x, y, 9, 0, Math.PI * 2);
          ctx.stroke();
        }
      } else if (hit.kind === "wall") {
        const wall = (frame.walls || []).find((item) => item.id === hit.id);
        const points = wall ? (wall.vertices || []).map(view.project) : [];
        if (points.length > 1) {
          ctx.beginPath();
          ctx.moveTo(points[0][0], points[0][1]);
          points.slice(1).forEach(([x, y]) => ctx.lineTo(x, y));
          ctx.closePath();
          ctx.stroke();
        }
      }

      ctx.restore();
    },

    // Drag feedback (#72 craft pass): a snap crosshair at the pointer and the
    // snapped x,y readout for the previewed entity.
    drawDragCue(ctx) {
      const pointer = this.dragPointer;
      const preview = this.drag && this.drag.preview;
      if (!pointer || !preview) return;
      const [px, py] = pointer;

      let world = null;
      if (preview.kind === "node") {
        world = preview.pos;
      } else if (preview.kind === "wall_vertex") {
        world = preview.vertices[preview.index];
      } else if (preview.vertices && preview.vertices.length) {
        const count = preview.vertices.length;
        world = [
          preview.vertices.reduce((sum, vertex) => sum + vertex[0], 0) / count,
          preview.vertices.reduce((sum, vertex) => sum + vertex[1], 0) / count
        ];
      }

      ctx.save();
      ctx.strokeStyle = "rgba(226, 232, 240, 0.7)";
      ctx.lineWidth = 1;
      ctx.setLineDash([3, 3]);
      ctx.beginPath();
      ctx.moveTo(px - 10, py);
      ctx.lineTo(px + 10, py);
      ctx.moveTo(px, py - 10);
      ctx.lineTo(px, py + 10);
      ctx.stroke();
      ctx.setLineDash([]);

      if (world) {
        const label = `${formatNumber(world[0])}, ${formatNumber(world[1])} m`;
        ctx.font = "600 10px ui-monospace, SFMono-Regular, monospace";
        const width = ctx.measureText(label).width;
        const lx = px + 14;
        const ly = py - 14;
        ctx.fillStyle = "rgba(11, 15, 20, 0.88)";
        ctx.fillRect(lx - 4, ly - 10, width + 8, 14);
        ctx.fillStyle = COLORS.text;
        ctx.fillText(label, lx, ly);
      }
      ctx.restore();
    },

    drawScaleBar(ctx, { w, h, scale, minX, minY, maxX, maxY, isometric }) {
      const step = niceStep(Math.max(maxX - minX, maxY - minY), scale, 64);
      const length = (isometric ? step * Math.SQRT2 : step) * scale;
      const x = 18;
      const y = h - 20;

      ctx.save();
      ctx.strokeStyle = COLORS.text;
      ctx.lineWidth = 1.5;
      ctx.beginPath();
      ctx.moveTo(x, y);
      ctx.lineTo(x + length, y);
      ctx.stroke();

      ctx.beginPath();
      ctx.moveTo(x, y - 4);
      ctx.lineTo(x, y + 4);
      ctx.moveTo(x + length, y - 4);
      ctx.lineTo(x + length, y + 4);
      ctx.stroke();

      ctx.fillStyle = COLORS.text;
      ctx.font = "500 10px ui-monospace, SFMono-Regular, monospace";
      ctx.textAlign = "left";
      ctx.textBaseline = "bottom";
      ctx.fillText(`${formatNumber(step)} m`, x, y - 7);
      ctx.restore();
    },

    // --- Drag editing (#34): local preview, one commit on release ---------

    pointerPos(event) {
      const rect = this.canvas.getBoundingClientRect();
      return [event.clientX - rect.left, event.clientY - rect.top];
    },

    // Nearest node, then wall endpoint, then whole wall, within the hit
    // radius (CSS px; DPR-scaled through the canvas transform).
    hitTest(px, py) {
      const view = this.view;
      const frame = this.frame;
      if (!view || !frame) return null;
      const radius2 = HIT_RADIUS_PX * HIT_RADIUS_PX;

      let best = null;
      let bestD2 = radius2;
      (frame.nodes || []).forEach((node) => {
        if (!node.pos) return;
        const [x, y] = view.project(node.pos);
        const d2 = dist2(px, py, x, y);
        if (d2 <= bestD2) {
          bestD2 = d2;
          best = { kind: "node", id: node.id };
        }
      });
      if (best) return best;

      best = null;
      bestD2 = radius2;
      (frame.walls || []).forEach((wall) => {
        (wall.vertices || []).forEach((vertex, index) => {
          const [x, y] = view.project(vertex);
          const d2 = dist2(px, py, x, y);
          if (d2 <= bestD2) {
            bestD2 = d2;
            best = { kind: "wall_vertex", id: wall.id, index };
          }
        });
      });
      if (best) return best;

      let bestDistance = HIT_RADIUS_PX;
      (frame.walls || []).forEach((wall) => {
        const points = (wall.vertices || []).map(view.project);
        if (points.length < 2) return;
        for (let i = 0; i < points.length; i += 1) {
          const a = points[i];
          const b = points[(i + 1) % points.length];
          const distance = pointSegmentDistance(px, py, a[0], a[1], b[0], b[1]);
          if (distance <= bestDistance) {
            bestDistance = distance;
            best = { kind: "wall", id: wall.id };
          }
        }
      });
      return best;
    },

    onPointerDown(event) {
      if (event.pointerType !== "mouse" || event.button !== 0) return;
      if (!this.frame || !this.view || this.drag) return;
      const [px, py] = this.pointerPos(event);
      const target = this.hitTest(px, py);
      if (!target) return;

      const [wx, wy] = this.view.unproject(px, py);
      const drag = { target, preview: null, pointerId: event.pointerId };

      if (target.kind === "node") {
        const node = (this.frame.nodes || []).find((n) => n.id === target.id);
        if (!node || !node.pos) return;
        // Grab offset keeps the node from jumping to the pointer.
        drag.offset = [node.pos[0] - wx, node.pos[1] - wy];
      } else {
        const wall = (this.frame.walls || []).find((w) => w.id === target.id);
        if (!wall || !wall.vertices || wall.vertices.length < 2) return;
        drag.wall = wall;
        if (target.kind === "wall_vertex") {
          const vertex = wall.vertices[target.index];
          drag.offset = [vertex[0] - wx, vertex[1] - wy];
        } else {
          drag.startWorld = [wx, wy];
          drag.startXY = wall.vertices.map((v) => [v[0], v[1]]);
        }
      }

      this.drag = drag;
      this.dragPointer = [px, py];
      try {
        this.canvas.setPointerCapture(event.pointerId);
      } catch (_error) {
        // Capture can fail for synthetic or already-released pointers; the
        // canvas listeners still receive the drag events.
      }
      this.canvas.style.cursor = "grabbing";
      event.preventDefault();
    },

    onPointerMove(event) {
      const [px, py] = this.pointerPos(event);

      if (!this.drag) {
        // Hover affordance only; no state changes, no server traffic.
        if (this.canvas && event.pointerType === "mouse") {
          const hit = this.hitTest(px, py);
          const key = hit ? `${hit.kind}:${hit.id}:${hit.index ?? ""}` : "";
          this.canvas.style.cursor = hit ? "grab" : "";
          if (key !== this.hoverKey) {
            this.hoverKey = key;
            this.hover = hit;
            this.scheduleDraw();
          }
        }
        return;
      }

      if (event.pointerId !== this.drag.pointerId) return;
      this.dragPointer = [px, py];
      const view = this.view;
      if (!view) return;
      const [wx, wy] = view.unproject(px, py);
      const { target } = this.drag;
      const bounds = view.bounds;
      const snap = this.snap && view.gridStep > 0 ? view.gridStep : null;
      let preview = null;

      if (target.kind === "node") {
        let x = wx + this.drag.offset[0];
        let y = wy + this.drag.offset[1];
        if (snap) {
          x = snapValue(x, snap);
          y = snapValue(y, snap);
        }
        preview = {
          kind: "node",
          id: target.id,
          pos: [
            clamp(x, bounds.min[0] - DRAG_BOUNDS_MARGIN, bounds.max[0] + DRAG_BOUNDS_MARGIN),
            clamp(y, bounds.min[1] - DRAG_BOUNDS_MARGIN, bounds.max[1] + DRAG_BOUNDS_MARGIN)
          ]
        };
      } else if (target.kind === "wall_vertex") {
        let x = wx + this.drag.offset[0];
        let y = wy + this.drag.offset[1];
        if (snap) {
          x = snapValue(x, snap);
          y = snapValue(y, snap);
        }
        x = clamp(x, bounds.min[0] - DRAG_BOUNDS_MARGIN, bounds.max[0] + DRAG_BOUNDS_MARGIN);
        y = clamp(y, bounds.min[1] - DRAG_BOUNDS_MARGIN, bounds.max[1] + DRAG_BOUNDS_MARGIN);
        [x, y] = guardWallVertex(x, y, this.drag.wall.vertices, target.index);
        preview = {
          kind: "wall_vertex",
          id: target.id,
          index: target.index,
          vertices: this.drag.wall.vertices.map((v, i) =>
            i === target.index ? [x, y, v[2]] : v
          )
        };
      } else {
        // Whole wall: one shared translation, snapped and clamped so EVERY
        // vertex stays inside bounds + margin.
        let dx = wx - this.drag.startWorld[0];
        let dy = wy - this.drag.startWorld[1];
        if (snap) {
          dx = snapValue(dx, snap);
          dy = snapValue(dy, snap);
        }
        const startXY = this.drag.startXY;
        dx = clampAxis(
          dx,
          Math.max(...startXY.map((v) => bounds.min[0] - DRAG_BOUNDS_MARGIN - v[0])),
          Math.min(...startXY.map((v) => bounds.max[0] + DRAG_BOUNDS_MARGIN - v[0]))
        );
        dy = clampAxis(
          dy,
          Math.max(...startXY.map((v) => bounds.min[1] - DRAG_BOUNDS_MARGIN - v[1])),
          Math.min(...startXY.map((v) => bounds.max[1] + DRAG_BOUNDS_MARGIN - v[1]))
        );
        preview = {
          kind: "wall",
          id: target.id,
          vertices: this.drag.wall.vertices.map((v, i) => [
            startXY[i][0] + dx,
            startXY[i][1] + dy,
            v[2]
          ])
        };
      }

      this.drag.preview = preview;
      this.scheduleDraw();
    },

    onPointerUp(event) {
      if (!this.drag || event.pointerId !== this.drag.pointerId || event.button !== 0) return;
      const { preview } = this.drag;

      if (preview) {
        // ONE commit event per drag; the server re-validates and re-renders.
        const payload =
          preview.kind === "node"
            ? { kind: "node", id: preview.id, pos: preview.pos }
            : preview.kind === "wall_vertex"
              ? {
                  kind: "wall_vertex",
                  id: preview.id,
                  index: preview.index,
                  pos: [preview.vertices[preview.index][0], preview.vertices[preview.index][1]]
                }
              : {
                  kind: "wall",
                  id: preview.id,
                  vertices: preview.vertices.map((v) => [v[0], v[1]])
                };
        if (this.snap && this.view && this.view.gridStep > 0) {
          payload.grid_step = this.view.gridStep;
        }
        this.pushEvent("commit_geometry", payload);
      }

      this.endDrag(event.pointerId);
    },

    onPointerCancel(event) {
      if (this.drag && event.pointerId === this.drag.pointerId) this.cancelDrag();
    },

    // Capture can be lost to the browser (window switch, gesture) without a
    // pointerup: never commit in that case.
    onLostPointerCapture(event) {
      if (this.drag && event.pointerId === this.drag.pointerId) this.cancelDrag();
    },

    onWindowBlur() {
      if (this.drag) this.cancelDrag();
    },

    onPointerLeave() {
      if (!this.hover && this.hoverKey === "") return;
      this.hover = null;
      this.hoverKey = "";
      this.scheduleDraw();
    },

    onKeyDown(event) {
      if (event.key !== "Escape" || !this.drag) return;
      event.preventDefault();
      this.cancelDrag();
    },

    cancelDrag() {
      const pointerId = this.drag ? this.drag.pointerId : null;
      this.drag = null;
      this.dragPointer = null;
      this.releasePointer(pointerId);
      this.scheduleDraw();
    },

    endDrag(pointerId) {
      this.drag = null;
      this.dragPointer = null;
      this.releasePointer(pointerId);
      this.scheduleDraw();
    },

    releasePointer(pointerId) {
      if (!this.canvas) return;
      try {
        if (pointerId != null && this.canvas.hasPointerCapture(pointerId)) {
          this.canvas.releasePointerCapture(pointerId);
        }
      } catch (_error) {
        // Pointer already released; nothing to do.
      }
      this.canvas.style.cursor = "";
    },

    destroyed() {
      if (this.canvas) {
        this.canvas.removeEventListener("pointerdown", this.onPointerDown);
        this.canvas.removeEventListener("pointermove", this.onPointerMove);
        this.canvas.removeEventListener("pointerup", this.onPointerUp);
        this.canvas.removeEventListener("pointercancel", this.onPointerCancel);
        this.canvas.removeEventListener("pointerleave", this.onPointerLeave);
        this.canvas.removeEventListener("lostpointercapture", this.onLostPointerCapture);
      }
      window.removeEventListener("blur", this.onWindowBlur);
      window.removeEventListener("keydown", this.onKeyDown);
      if (this.observer) this.observer.disconnect();
      if (this.raf) cancelAnimationFrame(this.raf);
      this.observer = null;
      this.raf = null;
      this.drag = null;
      this.hover = null;
    }
  };

  // --- ThreeScene hook (#72) ---------------------------------------------
  // Freely-orbitable 3D view through the documented escape hatch: vendored
  // three.js r185 (minified core + module) and OrbitControls, loaded lazily
  // through the same-origin import map. This hook is a viewer only; editing
  // stays on the Canvas 2D path (ADR 0002). Z is real height: the camera is
  // Z-up and the floor grid lies on z = 0.
  let threeModules = null;

  function loadThreeModules() {
    if (!threeModules) {
      threeModules = Promise.all([
        import("three"),
        import("/assets/vendor/OrbitControls.js")
      ])
        .then(([THREE, controls]) => ({ THREE, OrbitControls: controls.OrbitControls }))
        .catch((error) => {
          // Do not cache the rejection: a later 3D activation retries the
          // import instead of latching the failure forever.
          threeModules = null;
          throw error;
        });
    }
    return threeModules;
  }

  const ThreeScene = {
    mounted() {
      this.THREE = null;
      this.OrbitControls = null;
      this.renderer = null;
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
      this.previousMode =
        this.el.dataset.view && this.el.dataset.view !== "three_d"
          ? this.el.dataset.view
          : "top_down";
      this.pixelRatio = clamp(window.devicePixelRatio || 1, 1, 2.5);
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
      this.loadingEl = this.el.querySelector(".scene-3d-loading");
      this.resetButton = this.el.querySelector(".scene-3d-reset");

      this.onResize = this.onResize.bind(this);

      this.handleEvent("sim_frame", (frame) => {
        this.frame = frame;
        if (this.active) this.syncFrame(frame);
      });

      this.handleEvent("view_mode", ({ mode }) => this.setMode(mode));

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

    // The hook pushed a mode back: the server assigns it and echoes it to the
    // 2D and 3D hooks, so the fallback stage and the segmented control agree.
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
        // Only WebGL2 support is a permanent failure; module-load errors are
        // retried on the next activation.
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
        .then(({ THREE, OrbitControls }) => {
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
      const canvas2d = document.getElementById("sim-canvas");
      if (canvas2d) canvas2d.hidden = true;
    },

    // Centered status while the three.js modules import.
    showLoading() {
      this.el.hidden = false;
      this.el.classList.remove("is-fallback");
      if (this.note) this.note.hidden = true;
      if (this.loadingEl) this.loadingEl.hidden = false;
      if (this.resetButton) this.resetButton.hidden = true;
      const canvas2d = document.getElementById("sim-canvas");
      if (canvas2d) canvas2d.hidden = true;
    },

    // WebGL2 (or module) unavailable: keep the Canvas 2D renderer visible and
    // explain the fallback instead of failing silently.
    showFallback() {
      this.el.hidden = false;
      this.el.classList.add("is-fallback");
      if (this.loadingEl) this.loadingEl.hidden = true;
      if (this.resetButton) this.resetButton.hidden = true;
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
      const canvas2d = document.getElementById("sim-canvas");
      if (canvas2d) canvas2d.hidden = false;
    },

    init() {
      const THREE = this.THREE;

      this.renderer = new THREE.WebGLRenderer({
        antialias: true,
        powerPreference: "high-performance"
      });
      this.pixelRatio = clamp(window.devicePixelRatio || 1, 1, 2.5);
      this.renderer.setPixelRatio(this.pixelRatio);
      this.renderer.setClearColor(SCENE3D_COLORS.background, 1);
      this.el.appendChild(this.renderer.domElement);

      this.scene = new THREE.Scene();
      this.scene.background = new THREE.Color(SCENE3D_COLORS.background);

      // Z is up in the physics world, so camera and controls are Z-up too.
      this.camera = new THREE.PerspectiveCamera(48, 1, 0.05, 2000);
      this.camera.up.set(0, 0, 1);

      this.controls = new this.OrbitControls(this.camera, this.renderer.domElement);
      this.controls.enableDamping = true;
      this.controls.dampingFactor = 0.08;
      this.controls.screenSpacePanning = true;
      this.controls.minPolarAngle = 0.05;
      // Stay above the floor plane: the scene is a room, not a planet.
      this.controls.maxPolarAngle = Math.PI / 2 - 0.02;

      // The orbit hint is a one-time affordance: fade it after the first
      // interaction, and keep the explicit reset control as the way back.
      this.onControlsStart = () => {
        if (this.hint) this.hint.classList.add("is-faded");
      };
      this.controls.addEventListener("start", this.onControlsStart);
      this.onResetView = () => this.resetView();
      if (this.resetButton) this.resetButton.addEventListener("click", this.onResetView);

      this.scene.add(new THREE.HemisphereLight(0xffffff, 0x1e293b, 1.2));

      const key = new THREE.DirectionalLight(0xffffff, 2.0);
      key.position.set(6, -8, 12);
      this.scene.add(key);

      const fill = new THREE.DirectionalLight(0x64748b, 0.8);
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
        emissiveIntensity: 0.6,
        roughness: 0.35
      });
      this.materials.rx = new THREE.MeshStandardMaterial({
        color: SCENE3D_COLORS.rx,
        emissive: 0x7c2d12,
        emissiveIntensity: 0.6,
        roughness: 0.35
      });
      this.materials.grid = new THREE.LineBasicMaterial({ color: SCENE3D_COLORS.grid });
      this.materials.gridStrong = new THREE.LineBasicMaterial({ color: SCENE3D_COLORS.gridStrong });

      ["los", "reflection", "diffraction", "transmission"].forEach((kind) => {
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
                opacity: 0.9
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
    },

    start() {
      if (this.raf) return;
      const loop = () => {
        this.raf = requestAnimationFrame(loop);
        if (!this.active) return;
        this.controls.update();
        this.renderer.render(this.scene, this.camera);
      };
      this.raf = requestAnimationFrame(loop);
    },

    frameBounds(frame) {
      const bounds = (frame && frame.bounds) || { min: [-5, -5], max: [5, 5] };
      const minX = Number(bounds.min[0]);
      const minY = Number(bounds.min[1]);
      const maxX = Number(bounds.max[0]);
      const maxY = Number(bounds.max[1]);

      return {
        minX,
        minY,
        maxX,
        maxY,
        cx: (minX + maxX) / 2,
        cy: (minY + maxY) / 2,
        span: Math.max(maxX - minX, maxY - minY, 1)
      };
    },

    frameCamera(bounds) {
      const distance = bounds.span * 1.15;
      this.controls.target.set(bounds.cx, bounds.cy, 0);
      this.camera.position.set(
        bounds.cx + distance * 0.75,
        bounds.cy - distance * 0.95,
        distance * 0.8
      );
      this.controls.minDistance = bounds.span * 0.2;
      this.controls.maxDistance = bounds.span * 6;
      this.controls.update();
    },

    // Explicit camera reset; auto-framing otherwise happens only once.
    resetView() {
      if (!this.controls) return;
      this.frameCamera(this.frameBounds(this.frame));
      this.hasFramed = true;
    },

    syncFrame(frame) {
      if (!this.scene) return;
      const bounds = this.frameBounds(frame);
      const key = [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].join(":");
      if (key !== this.boundsKey) {
        this.boundsKey = key;
        this.syncGrid(bounds);
      }
      if (!this.hasFramed) {
        this.frameCamera(bounds);
        this.hasFramed = true;
      }
      this.syncWalls(frame.walls || []);
      this.syncPaths(frame.paths || []);
      this.syncNodes(frame.nodes || [], bounds);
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

    // Walls are planar polygons with real z (the demo walls span z -1..+1).
    // Project onto the wall plane and ear-clip so concave walls triangulate
    // correctly instead of a centroid fan that spills outside the polygon.
    wallGeometryData(vertices) {
      const THREE = this.THREE;
      const points = vertices.map((v) => [
        Number(v[0]) || 0,
        Number(v[1]) || 0,
        Number(v[2]) || 0
      ]);
      const count = points.length;
      const edges = [];
      for (let i = 0; i < count; i += 1) {
        const a = points[i];
        const b = points[(i + 1) % count];
        edges.push(a[0], a[1], a[2], b[0], b[1], b[2]);
      }

      // Newell's method gives a stable plane normal for the vertex loop.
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
        // Degenerate polygon: fall back to the centroid fan.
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
          entry = { mesh: null, edge: null, geometry: null, edgeGeometry: null, count: 0 };
          this.walls.set(wall.id, entry);
        }

        if (!entry.mesh || entry.count !== vertices.length) {
          // Topology changed: replace buffers and dispose the old ones.
          this.disposeWall(entry);
          entry.geometry = this.trackGeometry(new THREE.BufferGeometry());
          entry.geometry.setAttribute("position", new THREE.Float32BufferAttribute(fan, 3));
          entry.geometry.computeVertexNormals();
          entry.mesh = new THREE.Mesh(entry.geometry, this.materials.wall);

          entry.edgeGeometry = this.trackGeometry(new THREE.BufferGeometry());
          entry.edgeGeometry.setAttribute("position", new THREE.Float32BufferAttribute(edges, 3));
          entry.edge = new THREE.LineSegments(entry.edgeGeometry, this.materials.wallEdge);

          entry.count = vertices.length;
          this.world.add(entry.mesh);
          this.world.add(entry.edge);
        } else {
          // Same topology (a moving/rotating wall): update in place.
          entry.geometry.attributes.position.array.set(fan);
          entry.geometry.attributes.position.needsUpdate = true;
          entry.geometry.computeVertexNormals();
          entry.edgeGeometry.attributes.position.array.set(edges);
          entry.edgeGeometry.attributes.position.needsUpdate = true;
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
      this.releaseGeometry(entry.geometry);
      this.releaseGeometry(entry.edgeGeometry);
      entry.mesh = null;
      entry.edge = null;
      entry.geometry = null;
      entry.edgeGeometry = null;
      entry.count = 0;
    },

    syncPaths(paths) {
      const THREE = this.THREE;
      const seen = new Set();

      paths.forEach((path, index) => {
        const points = path.points || [];
        if (points.length < 2) return;
        const kind =
          path.kind === "reflection" || path.kind === "diffraction" || path.kind === "transmission"
            ? path.kind
            : "los";
        const key = `${index}:${kind}`;
        seen.add(key);

        const positions = [];
        points.forEach((p) => positions.push(Number(p[0]) || 0, Number(p[1]) || 0, Number(p[2]) || 0));

        let entry = this.paths.get(key);
        if (!entry) {
          entry = { line: null, geometry: null, count: 0, positions: null };
          this.paths.set(key, entry);
        }

        const changed =
          !entry.positions ||
          entry.positions.length !== positions.length ||
          positions.some((value, i) => value !== entry.positions[i]);

        if (!entry.line || entry.count !== points.length) {
          this.disposePath(entry);
          entry.geometry = this.trackGeometry(new THREE.BufferGeometry());
          entry.geometry.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
          entry.line = new THREE.Line(entry.geometry, this.materials[kind]);
          entry.count = points.length;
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

    // LineDashedMaterial needs a lineDistance attribute. Do it in place (no
    // new buffer per frame) and only when the path points changed.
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
          entry = { group: new THREE.Group(), sphere: null, stem: null };
          entry.sphere = new THREE.Mesh(this.sphereGeometry, this.materials[type]);
          entry.stem = new THREE.Mesh(this.stemGeometry, this.materials[type]);
          // CylinderGeometry is Y-aligned; rotate it onto the world's z axis.
          entry.stem.rotation.x = Math.PI / 2;
          entry.group.add(entry.sphere);
          entry.group.add(entry.stem);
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
      if (this.observer) this.observer.disconnect();
      this.observer = null;
      if (this.controls && this.onControlsStart) {
        this.controls.removeEventListener("start", this.onControlsStart);
      }
      if (this.resetButton && this.onResetView) {
        this.resetButton.removeEventListener("click", this.onResetView);
      }
      if (this.controls) this.controls.dispose();
      this.walls.forEach((entry) => this.disposeWall(entry));
      this.walls.clear();
      this.paths.forEach((entry) => this.disposePath(entry));
      this.paths.clear();
      this.nodes.clear();
      this.geometries.forEach((geometry) => geometry.dispose());
      this.geometries.clear();
      Object.values(this.materials).forEach((material) => material.dispose());
      this.materials = {};
      if (this.renderer) {
        this.renderer.dispose();
        // dispose() frees three's objects but not the WebGL context itself.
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

  const DspCharts = {
    mounted() {
      this.charts = {};
      this.history = [];
      this.lastTick = -1;
      this.pendingFrame = null;
      this.raf = null;
      this.observer = null;

      this.resize = this.resize.bind(this);
      this.renderFrame = this.renderFrame.bind(this);

      if (!window.echarts) {
        this.el.querySelectorAll(".chart").forEach((el) => {
          el.textContent = "Chart library failed to load.";
        });
        return;
      }

      ["constellation", "waveform", "spectrum", "ber"].forEach((id) => {
        const el = document.getElementById(`chart-${id}`);
        if (!el) return;
        const chart = window.echarts.init(el, null, { renderer: "canvas" });
        this.charts[id] = chart;
        chart.setOption(this.optionsFor(id), true);
      });

      this.handleEvent("sim_frame", (frame) => this.onFrame(frame));

      if (typeof ResizeObserver !== "undefined") {
        this.observer = new ResizeObserver(this.resize);
        this.observer.observe(this.el);
      } else {
        window.addEventListener("resize", this.resize);
      }

      requestAnimationFrame(this.resize);
    },

    onFrame(frame) {
      if (!this.charts.constellation) return;

      if (typeof frame.tick === "number" && frame.tick <= this.lastTick) {
        this.history = [];
      }

      if (typeof frame.tick === "number") {
        this.lastTick = frame.tick;
      }

      const ber = frame.metrics && Number.isFinite(Number(frame.metrics.ber)) ? Number(frame.metrics.ber) : 0;
      this.history.push({ tick: frame.tick || 0, ber });
      if (this.history.length > 120) this.history.shift();

      this.pendingFrame = frame;
      if (this.raf) return;
      this.raf = requestAnimationFrame(() => {
        this.raf = null;
        this.renderFrame(this.pendingFrame);
      });
    },

    renderFrame(frame) {
      if (!frame) return;

      const dsp = frame.dsp || {};
      const constellation = dsp.constellation || [];
      const waveform = (dsp.waveform || []).map((value, index) => [index, value]);
      const spectrum = (dsp.spectrum || []).map((value, index) => [index, value]);
      const ber = this.history.map((entry) => [entry.tick, entry.ber]);

      this.charts.constellation &&
        this.charts.constellation.setOption({ series: [{ data: constellation }] });
      this.charts.waveform && this.charts.waveform.setOption({ series: [{ data: waveform }] });
      this.charts.spectrum && this.charts.spectrum.setOption({ series: [{ data: spectrum }] });
      this.charts.ber && this.charts.ber.setOption({ series: [{ data: ber }] });
    },

    optionsFor(id) {
      const base = {
        animation: false,
        backgroundColor: "transparent",
        grid: { left: 8, right: 8, top: 8, bottom: 8 },
        textStyle: { color: COLORS.text, fontFamily: "ui-monospace, SFMono-Regular, monospace" }
      };

      if (id === "constellation") {
        return {
          ...base,
          tooltip: { show: false },
          xAxis: { type: "value", min: -1.6, max: 1.6, show: false },
          yAxis: { type: "value", min: -1.6, max: 1.6, show: false },
          series: [
            {
              type: "scatter",
              data: [],
              symbolSize: 5,
              itemStyle: { color: COLORS.tx, opacity: 0.85 }
            }
          ]
        };
      }

      if (id === "ber") {
        return {
          ...base,
          tooltip: {
            trigger: "axis",
            backgroundColor: "#111827",
            borderColor: "#1f2937",
            textStyle: { color: COLORS.text, fontSize: 11 },
            formatter: (params) => {
              const point = params && params[0];
              return point ? `tick ${point.data[0]}<br/>BER ${Number(point.data[1]).toFixed(4)}` : "";
            }
          },
          xAxis: { type: "value", show: false },
          yAxis: {
            type: "value",
            min: 0,
            max: 0.5,
            splitNumber: 2,
            axisLabel: { color: COLORS.muted, fontSize: 9 },
            splitLine: { lineStyle: { color: COLORS.grid } }
          },
          series: [
            {
              type: "line",
              data: [],
              showSymbol: false,
              smooth: false,
              lineStyle: { color: COLORS.reflection, width: 2 },
              areaStyle: { color: "rgba(251, 146, 60, 0.12)" }
            }
          ]
        };
      }

      return {
        ...base,
        tooltip: { show: false },
        xAxis: { type: "value", show: false },
        yAxis: { type: "value", show: false },
        series: [
          {
            type: "line",
            data: [],
            showSymbol: false,
            smooth: true,
            lineStyle: { color: id === "waveform" ? COLORS.tx : "#818cf8", width: 2 },
            areaStyle: {
              color: id === "waveform" ? "rgba(34, 211, 238, 0.10)" : "rgba(129, 140, 248, 0.10)"
            }
          }
        ]
      };
    },

    resize() {
      Object.values(this.charts).forEach((chart) => chart.resize());
    },

    destroyed() {
      if (this.observer) this.observer.disconnect();
      else window.removeEventListener("resize", this.resize);
      if (this.raf) cancelAnimationFrame(this.raf);
      Object.values(this.charts).forEach((chart) => chart.dispose());
      this.charts = {};
    }
  };

  // Undo shortcut (#37): Ctrl/Cmd+Z pushes the same "undo" event as the Undo
  // button. Text inputs keep their native undo; Shift+Z (redo) is deferred.
  const UndoKeys = {
    mounted() {
      this.onKeyDown = (event) => {
        if (!(event.ctrlKey || event.metaKey) || event.shiftKey || event.altKey) return;
        if (event.key !== "z" && event.key !== "Z") return;
        const target = event.target;
        const tag = target ? target.tagName : "";
        if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return;
        if (target && target.isContentEditable) return;
        event.preventDefault();
        this.pushEvent("undo", {});
      };
      window.addEventListener("keydown", this.onKeyDown);
    },
    destroyed() {
      window.removeEventListener("keydown", this.onKeyDown);
    }
  };

  const Hooks = { SimCanvas, ThreeScene, DspCharts, UndoKeys };
  window.liveHooks = Hooks;

  const csrfToken = document.querySelector("meta[name='csrf-token']")?.getAttribute("content");

  if (window.LiveView && window.Phoenix) {
    const liveSocket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
      params: { _csrf_token: csrfToken },
      hooks: Hooks
    });

    liveSocket.connect();
    window.liveSocket = liveSocket;
  } else {
    console.error("Phoenix LiveView assets failed to load.");
  }
})();

import { clamp } from "./shared.js";

// Wavefront pulses + TX ground emission rings for the 3D propagation stage.
// Extracted from three_scene.js; operates on the host ThreeScene object.

export function buildPulses(host, SCENE3D_COLORS) {
  const THREE = host.THREE;
  if (!THREE || !host.world) return;
  host.pulseGroup = new THREE.Group();
  host.pulseGroup.visible = host.pulsesOn && !host.reducedMotion;
  const pulseGeo = host.trackGeometry(new THREE.SphereGeometry(1, 10, 8));
  const pulseMat = new THREE.MeshBasicMaterial({ transparent: true, opacity: 0.95, blending: THREE.AdditiveBlending, depthWrite: false });
  host.materials.pulse = pulseMat;
  host.pulseMesh = new THREE.InstancedMesh(pulseGeo, pulseMat, 128);
  host.pulseMesh.instanceMatrix.setUsage(THREE.DynamicDrawUsage);
  host.pulseMesh.frustumCulled = false;
  host.pulseGroup.add(host.pulseMesh);
  host.world.add(host.pulseGroup);
  host.txRings = [];
  host.pulseClock = 0;
  host.pulseLastNow = 0;
}
export function updatePulses(host, pathDelayNs) {
  const THREE = host.THREE;
  if (!THREE) return;
  const now = performance.now();
  const tickAdvancing = host.frame != null;
  if (host.pulsesOn && !host.reducedMotion && tickAdvancing) {
    const dt = host.pulseLastNow ? Math.min((now - host.pulseLastNow) / 1000, 0.1) : 0;
    host.pulseClock += dt;
  }
  host.pulseLastNow = now;
  if (host.pulseGroup) host.pulseGroup.visible = host.pulsesOn && !host.reducedMotion;
  host.txRings.forEach((r) => {
    if (!r.mesh) return;
    const phase = (host.pulseClock * 0.5 + (r.phase || 0)) % 1;
    const radius = 0.2 + phase * 2.2;
    r.mesh.scale.set(radius, radius, 1);
    r.mesh.position.z = 0.02 + (r.phase || 0) * 0.01;
    if (r.material) r.material.opacity = (0.55 * (1 - phase) + 0.05);
  });
  if (!host.pulseGroup || !host.pulseMesh || !host.pulsesOn || host.reducedMotion || !tickAdvancing) {
    if (host.pulseMesh) host.pulseMesh.count = 0;
    return;
  }
  const entries = [];
  let maxExcessPop = 0;
  const delays = [];
  host.paths.forEach((entry) => {
    if (!entry || !entry.positions || entry.visible === false) return;
    const p = entry.pathData || entry.path;
    const d = p ? pathDelayNs(p) : null;
    delays.push(d);
    if (d != null && Number.isFinite(d)) maxExcessPop = Math.max(maxExcessPop, d);
  });
  const maxExcess = Math.max(maxExcessPop, 1);
  let idx = 0;
  const dummy = new THREE.Object3D();
  const span = (host.currentBounds && host.currentBounds.span) || 10;
  const baseR = clamp(span * 0.008, 0.02, 0.12);
  host.paths.forEach((entry) => {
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
    const trav = ((host.pulseClock * speed + start) % 1 + 1) % 1;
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
    host.pulseMesh.setMatrixAt(idx, dummy.matrix);
    idx += 1;
  });
  host.pulseMesh.count = idx;
  if (host.pulseMesh.instanceMatrix) host.pulseMesh.instanceMatrix.needsUpdate = true;
  void entries;
}
export function updatePulseRings(host, frame, SCENE3D_COLORS) {
  const THREE = host.THREE;
  if (!THREE || !host.pulseGroup || !host.world) return;
  host.txRings.forEach((r) => {
    if (r.group && host.pulseGroup) host.pulseGroup.remove(r.group);
    if (r.geometry) host.releaseGeometry(r.geometry);
    if (r.material) r.material.dispose();
  });
  host.txRings = [];
  const txNodes = ((frame && frame.nodes) || []).filter((n) => n.type === "tx" && n.pos);
  txNodes.forEach((tx) => {
    const x = Number(tx.pos[0]) || 0;
    const y = Number(tx.pos[1]) || 0;
    for (let i = 0; i < 3; i += 1) {
      const geo = host.trackGeometry(new THREE.RingGeometry(0.9, 1, 48));
      const base = SCENE3D_COLORS.tx;
      const mat = new THREE.MeshBasicMaterial({ color: base, transparent: true, opacity: 0.5 - i * 0.12, depthWrite: false, side: THREE.DoubleSide });
      const mesh = new THREE.Mesh(geo, mat);
      mesh.position.set(x, y, 0.02 + i * 0.01);
      mesh.rotation.x = 0;
      mesh.renderOrder = 2;
      host.pulseGroup.add(mesh);
      host.txRings.push({ mesh, geometry: geo, material: mat, group: mesh, phase: i / 3, x, y });
    }
  });
}
export function disposePulses(host) {
  if (host.pulseMesh) {
    if (host.pulseGroup) host.pulseGroup.remove(host.pulseMesh);
    else if (host.world) host.world.remove(host.pulseMesh);
    if (host.pulseMesh.geometry) host.releaseGeometry(host.pulseMesh.geometry);
    host.pulseMesh = null;
  }
  if (host.txRings && host.txRings.length) {
    host.txRings.forEach((r) => {
      if (r.group && host.pulseGroup) host.pulseGroup.remove(r.group);
      else if (r.mesh && host.pulseGroup) host.pulseGroup.remove(r.mesh);
      if (r.geometry) host.releaseGeometry(r.geometry);
      if (r.material) r.material.dispose();
    });
    host.txRings = [];
  }
  if (host.pulseGroup) {
    if (host.world) host.world.remove(host.pulseGroup);
    host.pulseGroup = null;
  }
}

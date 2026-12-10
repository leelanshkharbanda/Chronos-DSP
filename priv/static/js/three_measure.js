export function measureStats(distance, carrierHz) {
  const d = Math.max(0, Number(distance) || 0);
  const f = Number(carrierHz) > 0 ? Number(carrierHz) : 2.4e9;
  const lambda = 299792458 / f;
  const fsplDb = d > 0.01 ? 20 * Math.log10((4 * Math.PI * d) / lambda) : 0;
  const r1 = 0.5 * Math.sqrt(lambda * d);
  return { d, fsplDb, r1 };
}

export function buildMeasure(host, colors) {
  const THREE = host.THREE;
  const CSS2DObject = host.CSS2DObject;
  host.measureColors = colors || null;
  if (!THREE) return;
  host.measureGroup = new THREE.Group();
  host.measureGroup.name = "rf-measure";
  host.measureGroup.visible = Boolean(host.measureOn);
  host.measureGroup.frustumCulled = false;
  host.world.add(host.measureGroup);
  host.measurePoints = [];
  host.measurePreviewPoint = null;
  host.measureLabelObj = null;
  host.measureLabelEl = null;
  host.measureMaterials = [];
  return host.measureGroup;
}

function rebuildMeasureVisuals(host) {
  const THREE = host.THREE;
  const CSS2DObject = host.CSS2DObject;
  if (!THREE) return;
  if (!host.measureGroup) return;

  const preservedLabelObj = host.measureLabelObj;
  const preservedLabelEl = host.measureLabelEl;

  while (host.measureGroup.children.length > 0) {
    const child = host.measureGroup.children[0];
    host.measureGroup.remove(child);
    if (child.geometry && child.geometry !== host.sphereGeometry) {
      if (typeof host.releaseGeometry === "function") host.releaseGeometry(child.geometry);
      else if (typeof child.geometry.dispose === "function") child.geometry.dispose();
    }
  }
  if (Array.isArray(host.measureMaterials)) {
    for (const material of host.measureMaterials) {
      if (material && typeof material.dispose === "function") material.dispose();
    }
  }
  host.measureMaterials = [];
  host.measureLabelObj = preservedLabelObj;
  host.measureLabelEl = preservedLabelEl;

  if (!host.measurePoints || host.measurePoints.length === 0) {
    if (host.measureLabelObj) host.measureLabelObj.visible = false;
    if (host.measureLabelEl && host.measureLabelEl.style) host.measureLabelEl.style.display = "none";
    host.requestRender?.();
    return;
  }

  const sphereGeometry = host.sphereGeometry || new THREE.SphereGeometry(1, 16, 12);

  for (const point of host.measurePoints) {
    const material = new THREE.MeshStandardMaterial({
      color: new THREE.Color((host.measureColors && (host.measureColors.accent || host.measureColors.tx)) || 0),
      emissive: new THREE.Color((host.measureColors && (host.measureColors.accent || host.measureColors.tx)) || 0),
      emissiveIntensity: 0.6,
    });
    host.measureMaterials.push(material);
    const marker = new THREE.Mesh(sphereGeometry, material);
    marker.scale.setScalar(0.14);
    marker.position.set(point.x, point.y, 0.08);
    host.measureGroup.add(marker);
  }

  const p1 = host.measurePoints[0];
  const p2 = host.measurePoints.length >= 2 ? host.measurePoints[1] : host.measurePreviewPoint;

  if (p1 && p2) {
    const dist = Math.hypot(p2.x - p1.x, p2.y - p1.y);
    if (dist > 0.02) {
      const geom = new THREE.TubeGeometry(new THREE.LineCurve3(new THREE.Vector3(p1.x, p1.y, 0.08), new THREE.Vector3(p2.x, p2.y, 0.08)), 1, 0.045, 8, false);
      if (typeof host.trackGeometry === "function") host.trackGeometry(geom);
      const tubeMaterial = new THREE.MeshStandardMaterial({
        color: new THREE.Color((host.measureColors && (host.measureColors.accent || host.measureColors.tx)) || 0),
        emissive: new THREE.Color((host.measureColors && (host.measureColors.accent || host.measureColors.tx)) || 0),
        emissiveIntensity: 0.6,
      });
      host.measureMaterials.push(tubeMaterial);
      const tube = new THREE.Mesh(geom, tubeMaterial);
      host.measureGroup.add(tube);

      let el = host.measureLabelEl;
      let labelObj = host.measureLabelObj;
      if (!labelObj || !el) {
        el = typeof document !== "undefined"
          ? document.createElement("div")
          : { className: "", style: {}, textContent: "" };
        el.className = "scene-3d-label is-measure";
        labelObj = new CSS2DObject(el);
        host.measureLabelObj = labelObj;
        host.measureLabelEl = el;
      }
      labelObj.position.set((p1.x + p2.x) / 2, (p1.y + p2.y) / 2, 0.45);
      labelObj.visible = true;
      if (el.style) el.style.display = "";
      host.measureLabelObj = labelObj;
      host.measureLabelEl = el;
      host.measureGroup.add(labelObj);
      updateMeasureLabel(host);
    } else {
      if (host.measureLabelObj) host.measureLabelObj.visible = false;
      if (host.measureLabelEl && host.measureLabelEl.style) host.measureLabelEl.style.display = "none";
    }
  }

  host.requestRender?.();
}

export function updateMeasureLabel(host) {
  if (!host.measureLabelEl || host.measurePoints.length === 0) return;
  const p1 = host.measurePoints[0];
  const p2 = host.measurePoints.length >= 2 ? host.measurePoints[1] : host.measurePreviewPoint;
  if (!p2) return;
  const d = Math.hypot(p2.x - p1.x, p2.y - p1.y);
  const carrierHz = (host.lastFrame || host.frame)?.metrics?.carrier_freq_hz ?? 2.4e9;
  const { fsplDb, r1 } = measureStats(d, carrierHz);
  host.measureLabelEl.textContent = `${d.toFixed(2)} m · FSPL ${fsplDb.toFixed(1)} dB · r₁ ${r1.toFixed(2)} m`;
}

export function setMeasureOn(host, on) {
  host.measureOn = Boolean(on);
  if (typeof document !== "undefined") document.documentElement.dataset.chronosMeasure = host.measureOn ? "on" : "off";
  if (host.measureGroup) host.measureGroup.visible = host.measureOn;
  if (!host.measureOn) clearMeasure(host);
  host.requestRender?.();
}

export function addMeasurePoint(host, point) {
  if (host.measurePoints.length >= 2) host.measurePoints = [point.clone()];
  else host.measurePoints.push(point.clone());
  host.measurePreviewPoint = null;
  rebuildMeasureVisuals(host);
}

export function updateMeasurePreview(host, point) {
  if (host.measurePoints.length !== 1) return;
  host.measurePreviewPoint = point.clone();
  rebuildMeasureVisuals(host);
}

export function clearMeasure(host) {
  host.measurePoints = [];
  host.measurePreviewPoint = null;
  if (host.measureGroup) {
    while (host.measureGroup.children.length > 0) {
      const child = host.measureGroup.children[0];
      host.measureGroup.remove(child);
      if (child.geometry && child.geometry !== host.sphereGeometry) {
        if (typeof host.releaseGeometry === "function") host.releaseGeometry(child.geometry);
        else if (typeof child.geometry.dispose === "function") child.geometry.dispose();
      }
    }
  }
  if (Array.isArray(host.measureMaterials)) {
    for (const material of host.measureMaterials) {
      if (material && typeof material.dispose === "function") material.dispose();
    }
  }
  host.measureMaterials = [];
  if (host.measureGroup && host.measureLabelObj && Array.isArray(host.measureGroup.children) && host.measureGroup.children.includes(host.measureLabelObj)) {
    host.measureGroup.remove(host.measureLabelObj);
  }
  if (host.measureLabelEl && typeof host.measureLabelEl.remove === "function") host.measureLabelEl.remove();
  host.measureLabelObj = null;
  host.measureLabelEl = null;
  host.requestRender?.();
}

export function disposeMeasure(host) {
  clearMeasure(host);
  if (host.measureGroup && host.world) host.world.remove(host.measureGroup);
  host.measureGroup = null;
}

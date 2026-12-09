// Antenna radiation pattern lobes for the 3D propagation stage.
// Mirrors the three_fresnel.js host-object pattern: build/update/dispose
// operations act on the host ThreeScene object passed in by the caller.

export function antennaGainRadius(theta, gainDbi, baseRadius) {
  const g = Math.max(-5, Math.min(15, Number(gainDbi) || 0));
  const p = 1 + Math.max(0, g) / 3.75;
  const req = baseRadius * (1 + 0.03 * Math.max(0, g));
  return req * Math.pow(Math.max(0, Math.sin(theta)), p);
}

function toVec3(p) {
  if (!p) return { x: 0, y: 0, z: 0 };
  if (Array.isArray(p)) {
    return { x: Number(p[0]) || 0, y: Number(p[1]) || 0, z: Number(p[2]) || 0 };
  }
  if (typeof p === "object") {
    if ("x" in p || "y" in p || "z" in p) {
      return { x: Number(p.x) || 0, y: Number(p.y) || 0, z: Number(p.z) || 0 };
    }
    if (p.pos) return toVec3(p.pos);
  }
  return { x: 0, y: 0, z: 0 };
}

function antennaDatasetOn(host) {
  try {
    const dataset =
      typeof document !== "undefined" && document && document.documentElement
        ? document.documentElement.dataset
        : null;
    if (dataset) return dataset.chronosAntennaPattern === "on";
  } catch (_error) {
    // Fall through to the host element dataset below.
  }
  try {
    const dataset = host && host.el && host.el.dataset ? host.el.dataset : null;
    return dataset ? dataset.chronosAntennaPattern === "on" : false;
  } catch (_error) {
    return false;
  }
}

function antennaColorsFor(host) {
  return host.antennaColors || host.SCENE3D_COLORS || {};
}

function previewPositionFor(previewMap, node) {
  if (!previewMap || !node) return null;
  const keys = [node.id, node.id != null ? String(node.id) : null, node.type];
  for (let i = 0; i < keys.length; i += 1) {
    const key = keys[i];
    if (key == null) continue;
    const value = typeof previewMap.get === "function" ? previewMap.get(key) : previewMap[key];
    if (value != null) return value;
  }
  return null;
}

function buildAntennaGeometry(THREE, gainDbi, baseRadius) {
  const thetaRings = 24;
  const phiSegments = 36;
  const positions = [];
  const indices = [];

  for (let ring = 0; ring <= thetaRings; ring += 1) {
    const theta = (ring / thetaRings) * Math.PI;
    const radius = antennaGainRadius(theta, gainDbi, baseRadius);
    const sinTheta = Math.sin(theta);
    const cosTheta = Math.cos(theta);
    for (let seg = 0; seg <= phiSegments; seg += 1) {
      const phi = (seg / phiSegments) * Math.PI * 2;
      positions.push(
        radius * sinTheta * Math.cos(phi),
        radius * sinTheta * Math.sin(phi),
        radius * cosTheta
      );
    }
  }

  const row = phiSegments + 1;
  for (let ring = 0; ring < thetaRings; ring += 1) {
    for (let seg = 0; seg < phiSegments; seg += 1) {
      const i0 = ring * row + seg;
      const i1 = i0 + 1;
      const i2 = i0 + row;
      const i3 = i2 + 1;
      indices.push(i0, i2, i1, i1, i2, i3);
    }
  }

  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
  geometry.setIndex(indices);
  if (geometry.computeVertexNormals) geometry.computeVertexNormals();
  return geometry;
}

function setMeshPosition(mesh, pos) {
  if (!mesh) return;
  if (mesh.position && typeof mesh.position.set === "function") {
    mesh.position.set(pos.x, pos.y, pos.z);
  } else if (mesh.position) {
    mesh.position.x = pos.x;
    mesh.position.y = pos.y;
    mesh.position.z = pos.z;
  } else {
    mesh.position = { x: pos.x, y: pos.y, z: pos.z };
  }
}

function uniqueList(candidates) {
  const seen = new Set();
  const list = [];
  (candidates || []).forEach((item) => {
    if (item && !seen.has(item)) {
      seen.add(item);
      list.push(item);
    }
  });
  return list;
}

function entryMeshes(entry) {
  if (!entry) return [];
  return uniqueList(
    entry.meshes || [entry.mesh, entry.solid, entry.solidMesh, entry.wire, entry.wireMesh, entry.wireframe]
  );
}

function entryMaterials(entry) {
  if (!entry) return [];
  return uniqueList([entry.solidMaterial, entry.wireMaterial, entry.wireframeMaterial, entry.material]);
}

function removeAntennaEntry(host, entry) {
  if (!host || !entry) return;
  const group = host.antennaGroup;
  entryMeshes(entry).forEach((mesh) => {
    if (group && typeof group.remove === "function") group.remove(mesh);
    else if (mesh.parent && typeof mesh.parent.remove === "function") mesh.parent.remove(mesh);
  });
  const geometry = entry.geometry;
  if (geometry) {
    if (typeof host.releaseGeometry === "function") host.releaseGeometry(geometry);
    else if (typeof geometry.dispose === "function") geometry.dispose();
  }
  entryMaterials(entry).forEach((material) => {
    if (material && typeof material.dispose === "function") material.dispose();
  });
}

export function buildAntenna(host, colors) {
  if (!host) return;
  host.antennaColors = colors || host.SCENE3D_COLORS || host.antennaColors || null;
  if (!host.antennaMeshes || typeof host.antennaMeshes.set !== "function") {
    host.antennaMeshes = new Map();
  }
  host.antennaOn = antennaDatasetOn(host);

  const THREE = host.THREE;
  if (!THREE || !host.world) return;

  if (!host.antennaGroup) {
    host.antennaGroup = new THREE.Group();
    host.antennaGroup.frustumCulled = false;
    host.antennaGroup.renderOrder = 3;
    host.world.add(host.antennaGroup);
  } else {
    host.antennaGroup.frustumCulled = false;
    host.antennaGroup.renderOrder = 3;
    const children = host.world.children;
    if (!Array.isArray(children) || !children.includes(host.antennaGroup)) {
      host.world.add(host.antennaGroup);
    }
  }
  host.antennaGroup.visible = host.antennaOn;
}

export function updateAntenna(host, previewMap) {
  if (!host) return;
  const frame = host.frame || host.lastFrame;
  if (!host.antennaOn || !frame?.nodes) {
    if (host.antennaGroup) host.antennaGroup.visible = false;
    return;
  }

  const THREE = host.THREE;
  if (!THREE || !host.world) return;
  if (!host.antennaMeshes || typeof host.antennaMeshes.set !== "function") {
    host.antennaMeshes = new Map();
  }
  if (!host.antennaGroup) {
    host.antennaGroup = new THREE.Group();
    host.antennaGroup.frustumCulled = false;
    host.antennaGroup.renderOrder = 3;
    host.world.add(host.antennaGroup);
  }
  const group = host.antennaGroup;
  group.visible = true;

  const metrics = frame.metrics || frame.meta || {};
  const nodes = frame.nodes || [];
  const colors = antennaColorsFor(host);
  const seenIds = new Set();
  const seenIdStrings = new Set();

  nodes.forEach((node) => {
    if (!node) return;
    const type = node.type === "tx" ? "tx" : node.type === "rx" ? "rx" : null;
    if (!type) return;
    const previewPos = previewPositionFor(previewMap, node);
    const rawPos = previewPos != null ? previewPos : node.pos;
    if (rawPos == null) return;

    const gainValue = type === "tx" ? metrics.tx_gain_dbi : metrics.rx_gain_dbi;
    const gain = Number(gainValue) || 0;
    const baseRadius = Math.max(0.85, Math.min(3.2, (host.currentBounds?.span || 10) * 0.24));
    const cacheKey = `${node.id}|${type}|${gain}|${baseRadius}`;
    const pos = toVec3(rawPos);

    let entry = host.antennaMeshes.get(node.id);
    const entryKey = entry ? entry.key ?? entry.cacheKey : null;
    if (entry && entryKey !== cacheKey) {
      removeAntennaEntry(host, entry);
      host.antennaMeshes.delete(node.id);
      entry = null;
    }

    if (!entry) {
      const geometry = buildAntennaGeometry(THREE, gain, baseRadius);
      const trackedGeometry = (host.trackGeometry ? host.trackGeometry(geometry) : geometry) || geometry;
      const color = type === "tx" ? colors.tx : colors.rx;
      const solidMaterial = new THREE.MeshBasicMaterial({
        color,
        transparent: true,
        opacity: 0.13,
        depthWrite: false,
        side: THREE.DoubleSide
      });
      const wireMaterial = new THREE.MeshBasicMaterial({
        color,
        transparent: true,
        opacity: 0.3,
        depthWrite: false,
        side: THREE.DoubleSide,
        wireframe: true
      });
      const solidMesh = new THREE.Mesh(trackedGeometry, solidMaterial);
      const wireMesh = new THREE.Mesh(trackedGeometry, wireMaterial);
      [solidMesh, wireMesh].forEach((mesh) => {
        mesh.frustumCulled = false;
        mesh.renderOrder = 3;
        mesh.raycast = () => {};
        mesh.visible = true;
      });
      group.add(solidMesh);
      group.add(wireMesh);
      entry = {
        id: node.id,
        nodeId: node.id,
        type,
        key: cacheKey,
        cacheKey,
        gain,
        baseRadius,
        geometry: trackedGeometry,
        mesh: solidMesh,
        solid: solidMesh,
        solidMesh,
        wire: wireMesh,
        wireMesh,
        wireframe: wireMesh,
        meshes: [solidMesh, wireMesh],
        material: solidMaterial,
        solidMaterial,
        wireMaterial,
        wireframeMaterial: wireMaterial
      };
      host.antennaMeshes.set(node.id, entry);
    }

    entryMeshes(entry).forEach((mesh) => {
      setMeshPosition(mesh, pos);
      mesh.visible = true;
    });
    seenIds.add(node.id);
    if (node.id != null) seenIdStrings.add(String(node.id));
  });

  Array.from(host.antennaMeshes.entries()).forEach(([meshNodeId, entry]) => {
    if (seenIds.has(meshNodeId)) return;
    if (meshNodeId != null && seenIdStrings.has(String(meshNodeId))) return;
    removeAntennaEntry(host, entry);
    host.antennaMeshes.delete(meshNodeId);
  });
}

export function disposeAntenna(host) {
  if (!host) return;
  const antennaMeshes = host.antennaMeshes;
  if (antennaMeshes && typeof antennaMeshes.values === "function") {
    Array.from(antennaMeshes.values()).forEach((entry) => removeAntennaEntry(host, entry));
  }
  if (host.antennaGroup) {
    if (host.world && typeof host.world.remove === "function") {
      host.world.remove(host.antennaGroup);
    } else if (host.antennaGroup.parent && typeof host.antennaGroup.parent.remove === "function") {
      host.antennaGroup.parent.remove(host.antennaGroup);
    }
    host.antennaGroup = null;
  }
  if (antennaMeshes && typeof antennaMeshes.clear === "function") antennaMeshes.clear();
}

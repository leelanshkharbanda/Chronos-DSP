function rasterDimensions(bytes, mime) {
  const view = new DataView(bytes);
  if (mime === "image/png") {
    if (view.byteLength < 24 || view.getUint32(0) !== 0x89504e47 ||
        view.getUint32(4) !== 0x0d0a1a0a || view.getUint32(12) !== 0x49484452) return null;
    return [view.getUint32(16), view.getUint32(20)];
  }
  if (mime !== "image/jpeg" || view.byteLength < 4 || view.getUint16(0) !== 0xffd8) return null;
  for (let pos = 2, count = 0; pos + 4 < view.byteLength && count < 512; count += 1) {
    if (view.getUint8(pos) !== 0xff) return null;
    const marker = view.getUint8(pos + 1);
    if (marker === 0xff) { pos += 1; continue; }
    if (marker === 0xda || marker === 0xd9) return null;
    const length = view.getUint16(pos + 2);
    if (length < 2 || pos + 2 + length > view.byteLength) return null;
    if ([0xc0, 0xc1, 0xc2].includes(marker) && length >= 8) {
      return [view.getUint16(pos + 7), view.getUint16(pos + 5)];
    }
    pos += 2 + length;
  }
  return null;
}

export const FloorReferenceFile = {
  mounted() {
    this.preview = this.el.querySelector("img");
    this.file = this.el.querySelector("input[type=file]");
    this.note = this.el.querySelector("p[role=status]");
    this.nextPoint = "a";
    this.onFile = async () => {
      this.image = null;
      this.preview.hidden = true;
      this.nextPoint = "a";
      const file = this.file.files?.[0];
      if (!file) return;
      const limit = Number(this.el.dataset.limit);
      const dimension = Number(this.el.dataset.dimension);
      try {
        if (file.size > limit) throw new Error();
        const dims = rasterDimensions(await file.arrayBuffer(), file.type);
        if (!dims || dims.some((value) => value < 1 || value > dimension)) throw new Error();
        const bitmap = await createImageBitmap(file);
        if (this.file.files?.[0] !== file) { bitmap.close(); return; }
        const canvas = document.createElement("canvas");
        canvas.width = bitmap.width;
        canvas.height = bitmap.height;
        canvas.getContext("2d").drawImage(bitmap, 0, 0);
        bitmap.close();
        const data = canvas.toDataURL(file.type, 0.85);
        const encoded = data.split(",")[1];
        if (!encoded || Math.floor(encoded.length * 3 / 4) - 2 > limit) throw new Error();
        this.image = { mime: file.type, image: encoded };
        this.preview.src = data;
        this.preview.hidden = false;
        this.note.textContent = `${canvas.width} × ${canvas.height} px. Pick points A and B or enter their pixels.`;
      } catch (_error) {
        if (this.file.files?.[0] !== file) return;
        this.note.textContent = "Choose a valid PNG or JPEG within the size limits.";
      }
    };
    this.onPreview = (event) => {
      const box = this.preview.getBoundingClientRect();
      const x = (event.clientX - box.left) * this.preview.naturalWidth / box.width;
      const y = (event.clientY - box.top) * this.preview.naturalHeight / box.height;
      this.el.elements.namedItem(this.nextPoint + "x").value = x.toFixed(2);
      this.el.elements.namedItem(this.nextPoint + "y").value = y.toFixed(2);
      this.nextPoint = this.nextPoint === "a" ? "b" : "a";
      this.note.textContent = "Point selected. Pick point " + this.nextPoint.toUpperCase() + " or edit the pixels below.";
    };
    this.onSubmit = (event) => {
      event.preventDefault();
      if (!this.image) {
        this.note.textContent = "Choose a valid image before applying its scale.";
        return;
      }
      const value = (name) => this.el.elements.namedItem(name).valueAsNumber;
      this.pushEvent("floor_reference", {
        ...this.image,
        pixel_a: [value("ax"), value("ay")],
        pixel_b: [value("bx"), value("by")],
        distance_m: value("distance"),
        anchor_m: [value("x"), value("y")]
      });
    };
    this.file.addEventListener("change", this.onFile);
    this.preview.addEventListener("click", this.onPreview);
    this.el.addEventListener("submit", this.onSubmit);
  },
  destroyed() {
    this.file.removeEventListener("change", this.onFile);
    this.preview.removeEventListener("click", this.onPreview);
    this.el.removeEventListener("submit", this.onSubmit);
  }
};

export function loadFloorReference(hook, reference, redraw) {
  hook.floorReference = reference;
  hook.floorImage = null;
  redraw();
  if (!reference || !/^data:image\/(png|jpeg);base64,/.test(reference.url)) return;
  const image = new Image();
  image.onload = () => {
    if (hook.floorReference !== reference) return;
    hook.floorImage = image;
    redraw();
  };
  image.src = reference.url;
}

export function drawFloorReference2D(hook, ctx, view) {
  const ref = hook.floorReference;
  if (view.isometric || !ref || !hook.floorImage) return;
  const [x, y] = view.project([ref.left, ref.top, 0]);
  const [right, bottom] = view.project([ref.right, ref.bottom, 0]);
  ctx.save();
  ctx.globalAlpha = 0.55;
  ctx.drawImage(hook.floorImage, x, y, right - x, bottom - y);
  ctx.restore();
}

export function updateFloorReference3D(hook) {
  if (hook.floorMesh) {
    hook.world?.remove(hook.floorMesh);
    hook.floorMesh.geometry.dispose();
    hook.floorMesh.material.map.dispose();
    hook.floorMesh.material.dispose();
    hook.floorMesh = null;
  }
  const ref = hook.floorReference;
  const THREE = hook.THREE;
  if (!hook.world || !THREE || !ref || !hook.floorImage) return;
  const texture = new THREE.Texture(hook.floorImage);
  texture.colorSpace = THREE.SRGBColorSpace;
  texture.needsUpdate = true;
  const material = new THREE.MeshBasicMaterial({ map: texture, transparent: true, opacity: 0.55, depthWrite: false });
  hook.floorMesh = new THREE.Mesh(new THREE.PlaneGeometry(ref.right - ref.left, ref.top - ref.bottom), material);
  hook.floorMesh.position.set((ref.left + ref.right) / 2, (ref.bottom + ref.top) / 2, -0.02);
  hook.floorMesh.renderOrder = -100;
  hook.world.add(hook.floorMesh);
}

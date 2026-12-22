// A square parameter map with one draggable point.
export class MapPicker {
  constructor(node, { left, right, bottom, top, describe, onMove, onSettle }) {
    Object.assign(this, { node, left, right, bottom, top, describe, onMove, onSettle });
    this.point = node.querySelector(".point");
    const drag = (event) => {
      const box = node.getBoundingClientRect();
      const fx = Math.min(1, Math.max(0, (event.clientX - box.left) / box.width));
      const fy = Math.min(1, Math.max(0, (event.clientY - box.top) / box.height));
      this.set(left + fx * (right - left), top - fy * (top - bottom));
      onMove(this.x, this.y);
    };
    node.addEventListener("pointerdown", (event) => {
      if (event.button !== 0) return;
      event.preventDefault();
      node.setPointerCapture(event.pointerId);
      this.point.focus({ preventScroll: true });
      this.dragging = true;
      drag(event);
    });
    node.addEventListener("pointermove", (event) => this.dragging && drag(event));
    const stop = () => {
      if (!this.dragging) return;
      this.dragging = false;
      onSettle(this.x, this.y);
    };
    node.addEventListener("pointerup", stop);
    node.addEventListener("pointercancel", stop);
    this.point.addEventListener("keydown", (event) => {
      const direction = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, 1], ArrowDown: [0, -1] }[event.key];
      if (!direction) return;
      event.preventDefault();
      const step = event.shiftKey ? 0.02 : 0.002;
      this.set(this.x + direction[0] * step * (right - left), this.y + direction[1] * step * (top - bottom));
      onMove(this.x, this.y);
      clearTimeout(this.timer);
      this.timer = setTimeout(() => onSettle(this.x, this.y), 350);
    });
  }

  set(x, y) {
    this.x = Math.min(this.right, Math.max(this.left, x));
    this.y = Math.min(this.top, Math.max(this.bottom, y));
    this.point.style.left = `${((this.x - this.left) / (this.right - this.left)) * 100}%`;
    this.point.style.top = `${((this.top - this.y) / (this.top - this.bottom)) * 100}%`;
    this.point.setAttribute("aria-label", `${this.describe(this.x, this.y)}. Move with the arrow keys.`);
  }
}

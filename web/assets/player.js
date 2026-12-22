import { $, palette, reducedMotion } from "./common.js";

// Play button and time slider shared by all simulations. Position runs 0 to 1.
export class Player {
  constructor({ seconds, draw }) {
    this.seconds = seconds;
    this.draw = draw;
    this.position = 0;
    this.button = $("play");
    this.range = $("scrub");
    this.button.addEventListener("click", () => (this.playing ? this.pause() : this.play()));
    this.range.addEventListener("input", () => {
      this.pause();
      this.seek(Number(this.range.value));
    });
  }

  seek(position) {
    this.position = Math.min(1, Math.max(0, position));
    this.range.value = this.position;
    this.draw(this.position);
  }

  play() {
    if (this.position >= 1) this.position = 0;
    this.playing = true;
    this.button.textContent = "Pause";
    let last = performance.now();
    const tick = (now) => {
      if (!this.playing) return;
      this.seek(this.position + (now - last) / 1000 / this.seconds);
      last = now;
      if (this.position >= 1) this.pause();
      else this.frame = requestAnimationFrame(tick);
    };
    cancelAnimationFrame(this.frame);
    this.frame = requestAnimationFrame(tick);
  }

  pause() {
    this.playing = false;
    cancelAnimationFrame(this.frame);
    this.button.textContent = "Play";
  }

  // New result: play it, or show the outcome when motion is unwelcome.
  start() {
    if (reducedMotion) {
      this.pause();
      this.seek(1);
    } else {
      this.position = 0;
      this.play();
    }
  }
}

// Heat frames mark walls with 0. Give wall cells the temperature next to them, so
// smoothing does not bleed the wall colour; the page draws walls sharply on top.
function beside(data, at, x, y, size) {
  return (x > 0 && data[at - 1]) || (x < size - 1 && data[at + 1]) || (y > 0 && data[at - size]) || (y < size - 1 && data[at + size]) || 128;
}

// Turns stacked byte frames into a small bitmap, blending neighbouring frames.
export class Frames {
  constructor(kind, wrap) {
    this.kind = kind;
    this.wrap = wrap;   // repeat one cell around the edge so tiles join smoothly
    this.bitmap = document.createElement("canvas");
  }

  async load({ meta, buffer, offset }) {
    // Colours first: a resize may repaint at any moment once the data is set.
    await this.recolor();
    this.size = meta.size;
    this.count = meta.frames;
    this.data = new Uint8Array(buffer, offset);
    this.bitmap.width = this.bitmap.height = this.size + (this.wrap ? 2 : 0);
    this.image = new ImageData(this.bitmap.width, this.bitmap.width);
    this.pixels = new Uint32Array(this.image.data.buffer);
  }

  async recolor() {
    this.colors = await palette(this.kind);
  }

  paint(position) {
    const { size, data, colors, pixels, wrap } = this;
    const exact = position * (this.count - 1);
    const frame = Math.min(this.count - 2, Math.floor(exact));
    const mix = exact - frame;
    const a = frame * size * size;
    const b = a + size * size;
    const width = this.bitmap.width;
    const pad = wrap ? 1 : 0;
    for (let y = 0; y < width; y += 1) {
      const sy = ((y - pad + size) % size) * size;
      for (let x = 0; x < width; x += 1) {
        const at = sy + ((x - pad + size) % size);
        const from = data[a + at];
        let value = Math.round(from + (data[b + at] - from) * mix);
        if (!wrap && value === 0) value = beside(data, a + at, x, y, size);
        pixels[y * width + x] = colors[wrap ? Math.max(1, value) : value];
      }
    }
    this.bitmap.getContext("2d").putImageData(this.image, 0, 0);
    return this.bitmap;
  }
}

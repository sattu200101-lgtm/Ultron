(function () {
  const canvas = document.getElementById("orb-canvas");
  if (!canvas) return;
  const ctx = canvas.getContext("2d");
  const dpr = window.devicePixelRatio || 1;
  const size = 250;
  canvas.width = size * dpr;
  canvas.height = size * dpr;
  ctx.scale(dpr, dpr);

  let state = "standby"; // standby | listening | thinking | speaking
  let energy = 0.08;
  let targetEnergy = 0.08;
  let t = 0;

  function setState(next) {
    state = next || "standby";
    const badge = document.getElementById("orb-state-badge");
    const btn = document.getElementById("btn-mic");
    const lbl = document.getElementById("mic-btn-label");
    if (badge) {
      badge.textContent = state.toUpperCase();
      badge.className = "state-badge " + state;
    }
    if (btn) {
      btn.classList.toggle("listening", state === "listening");
    }
    if (lbl) {
      lbl.textContent = state === "listening" ? "LISTENING..." :
                        state === "thinking" ? "PROCESSING" :
                        state === "speaking" ? "SPEAKING" : "TAP TO SPEAK";
    }
  }

  function setEnergy(val) {
    targetEnergy = Math.max(0.05, Math.min(1, Number(val) || 0.05));
  }

  function draw() {
    t += state === "thinking" ? 0.065 : state === "speaking" ? 0.045 : state === "listening" ? 0.04 : 0.018;
    energy += (targetEnergy - energy) * 0.18;
    if (state === "standby") targetEnergy = 0.08 + 0.04 * Math.sin(t * 2);
    if (state === "thinking") targetEnergy = 0.45 + 0.25 * Math.sin(t * 5);

    ctx.clearRect(0, 0, size, size);
    const cx = size / 2;
    const cy = size / 2;

    // Outer radial glow
    const glowGrad = ctx.createRadialGradient(cx, cy, 36, cx, cy, 118);
    if (state === "listening" || state === "thinking") {
      glowGrad.addColorStop(0, "rgba(255, 107, 0, 0.32)");
      glowGrad.addColorStop(0.6, "rgba(0, 212, 255, 0.12)");
      glowGrad.addColorStop(1, "rgba(4, 8, 18, 0)");
    } else {
      glowGrad.addColorStop(0, "rgba(0, 212, 255, 0.28)");
      glowGrad.addColorStop(0.6, "rgba(255, 107, 0, 0.12)");
      glowGrad.addColorStop(1, "rgba(4, 8, 18, 0)");
    }
    ctx.fillStyle = glowGrad;
    ctx.beginPath();
    ctx.arc(cx, cy, 118, 0, Math.PI * 2);
    ctx.fill();

    // Spectrum bars
    const bars = 48;
    const baseR = 72;
    for (let i = 0; i < bars; i++) {
      const a = (i / bars) * Math.PI * 2 + t * 0.4;
      const wave = Math.sin(i * 0.55 + t * 4) * 0.5 + 0.5;
      const len = 5 + energy * 26 * (0.45 + 0.55 * wave);
      const x1 = cx + Math.cos(a) * baseR;
      const y1 = cy + Math.sin(a) * baseR;
      const x2 = cx + Math.cos(a) * (baseR + len);
      const y2 = cy + Math.sin(a) * (baseR + len);
      ctx.strokeStyle = i % 3 === 0 ? "rgba(255, 125, 25, 0.85)" : "rgba(0, 212, 255, 0.78)";
      ctx.lineWidth = 2.2;
      ctx.beginPath();
      ctx.moveTo(x1, y1);
      ctx.lineTo(x2, y2);
      ctx.stroke();
    }

    // Counter-rotating HUD arc rings
    ctx.save();
    ctx.translate(cx, cy);
    ctx.rotate(t);
    ctx.strokeStyle = "rgba(0, 212, 255, 0.72)";
    ctx.lineWidth = 2;
    ctx.setLineDash([22, 12, 8, 10]);
    ctx.beginPath();
    ctx.arc(0, 0, 62, 0, Math.PI * 2);
    ctx.stroke();
    ctx.restore();

    ctx.save();
    ctx.translate(cx, cy);
    ctx.rotate(-t * 1.4);
    ctx.strokeStyle = "rgba(255, 107, 0, 0.85)";
    ctx.lineWidth = 2.2;
    ctx.setLineDash([14, 18]);
    ctx.beginPath();
    ctx.arc(0, 0, 108, 0, Math.PI * 2);
    ctx.stroke();
    ctx.restore();

    requestAnimationFrame(draw);
  }

  draw();
  window.UltronOrb = { setState, setEnergy };
})();
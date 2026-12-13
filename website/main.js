// Dayline website: scales the device scenes and plays their small demos.
// Demos run only while their scene is on screen and the tab is visible.
// With "Reduce Motion" every scene shows its finished state instead.
(() => {
  "use strict";
  const doc = document;
  doc.documentElement.classList.add("js");
  const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;

  // ---------- Scaled scenes ----------
  const scalers = [...doc.querySelectorAll("[data-scale]")];
  const fit = () => {
    for (const s of scalers) {
      const small = s.dataset.scaleSm && matchMedia("(max-width: 699px)").matches;
      const [w] = (small ? s.dataset.scaleSm : s.dataset.scale).split("x").map(Number);
      const k = Math.min(1, s.clientWidth / w);
      s.querySelector(".scaled").style.transform = `scale(${k})`;
    }
  };
  fit();
  addEventListener("resize", fit);

  // ---------- Visibility gate ----------
  const visible = new WeakMap();
  const waiters = new WeakMap();
  const wake = (el) => {
    for (const r of waiters.get(el) || []) r();
    waiters.set(el, []);
  };
  const gateObserver = new IntersectionObserver((entries) => {
    for (const e of entries) {
      visible.set(e.target, e.isIntersecting);
      if (e.isIntersecting) wake(e.target);
    }
  }, { threshold: 0.2 });
  const watched = new Set();
  doc.addEventListener("visibilitychange", () => {
    if (!doc.hidden) for (const el of watched) if (visible.get(el)) wake(el);
  });
  const whenVisible = async (el) => {
    while (!visible.get(el) || doc.hidden) {
      await new Promise((r) => (waiters.get(el) || waiters.set(el, []).get(el)).push(r));
    }
  };
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const step = async (el, ms) => { await sleep(ms); await whenVisible(el); };
  const run = (el, fn) => {
    watched.add(el);
    gateObserver.observe(el);
    whenVisible(el).then(() => fn(el));
  };

  // ---------- Scroll reveal ----------
  const revealer = new IntersectionObserver((entries) => {
    for (const e of entries) {
      if (e.isIntersecting) { e.target.classList.add("in"); revealer.unobserve(e.target); }
    }
  }, { threshold: 0.12, rootMargin: "0px 0px -40px 0px" });
  doc.querySelectorAll(".reveal").forEach((el) => revealer.observe(el));

  // ---------- Real app screens: crossfade through a phone's screenshots ----------
  const shots = async (phone) => {
    const frames = [...phone.querySelectorAll(".shot")];
    const hold = Number(phone.dataset.hold || 3800);
    let i = 0;
    await step(phone, hold);
    for (;;) {
      const next = (i + 1) % frames.length;
      if (next === 0) {
        frames[0].classList.add("on");
        frames.forEach((f, j) => { f.classList.remove("under"); if (j) f.classList.remove("on"); });
      } else {
        frames[next].classList.add("on");
        // A sheet rises over the screen below it, so that one stays put.
        if (frames[next].classList.contains("sheet")) frames[i].classList.add("under");
        else frames[i].classList.remove("on");
      }
      i = next;
      await step(phone, hold);
    }
  };

  // ---------- Ramble ----------
  const rambleText = "I have to renew my passport this week. Oh, and call mum on Sunday. And we still need a new kitchen tap for the renovation.";
  const ramble = async (root) => {
    const transcript = root.querySelector(".r-transcript");
    const state = root.querySelector(".r-state");
    const add = root.querySelector(".r-add");
    for (;;) {
      root.classList.remove("thinking", "results");
      transcript.textContent = "";
      state.textContent = "Listening";
      root.classList.add("listening");
      await step(root, 1000);
      for (const word of rambleText.split(" ")) {
        const span = doc.createElement("span");
        span.textContent = `${word} `;
        transcript.append(span);
        await step(root, 140 + Math.random() * 150);
      }
      await step(root, 700);
      root.classList.remove("listening");
      root.classList.add("thinking");
      state.textContent = "Thinking";
      await step(root, 1900);
      root.classList.remove("thinking");
      root.classList.add("results");
      state.textContent = "3 tasks found";
      await step(root, 2800);
      add.classList.add("press");
      await step(root, 220);
      add.classList.remove("press");
      await step(root, 1500);
    }
  };

  // ---------- Mac Quick Entry: the shortcut (⌃⌥⌘Space, the default) opens the real panel, Return saves ----------
  const quickEntry = async (root) => {
    const key = (k) => root.querySelector(`[data-key="${k}"]`);
    for (;;) {
      await step(root, 1200);
      for (const k of ["ctrl", "opt", "cmd", "space"]) { key(k).classList.add("down"); await step(root, 170); }
      await step(root, 200);
      root.classList.add("open");
      for (const k of ["ctrl", "opt", "cmd", "space"]) key(k).classList.remove("down");
      await step(root, 3200);
      key("ret").classList.add("down");
      await step(root, 200);
      key("ret").classList.remove("down");
      root.classList.remove("open");
      root.classList.add("saved");
      await step(root, 2300);
      root.classList.remove("saved");
      await step(root, 900);
    }
  };

  // ---------- Hero parallax ----------
  const scene = doc.querySelector(".scene");
  if (scene && !reduceMotion && matchMedia("(pointer: fine)").matches) {
    const layers = [...scene.querySelectorAll("[data-depth]")];
    let frame = 0;
    doc.querySelector(".hero").addEventListener("pointermove", (e) => {
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(() => {
        const x = e.clientX / innerWidth - 0.5;
        const y = e.clientY / innerHeight - 0.5;
        for (const l of layers) {
          const d = Number(l.dataset.depth);
          l.style.transform = `translate(${(x * d).toFixed(1)}px, ${(y * d * 0.6).toFixed(1)}px)`;
        }
      });
    });
  }

  // ---------- Start ----------
  const rb = doc.querySelector("[data-ramble]");
  const qe = doc.querySelector("[data-quickentry]");

  if (reduceMotion) {
    if (rb) {
      rb.classList.add("results");
      rb.querySelector(".r-transcript").textContent = rambleText;
      rb.querySelector(".r-state").textContent = "3 tasks found";
    }
    if (qe) qe.classList.add("open");
    return;
  }

  doc.querySelectorAll("[data-shots]").forEach((p) => run(p, shots));
  if (rb) run(rb, ramble);
  if (qe) run(qe, quickEntry);
})();

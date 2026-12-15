// Shared site controls. Each page is a complete document with permanent links.
(() => {
  "use strict";
  const site = document.body;
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  const appearance = matchMedia("(prefers-color-scheme: dark)");
  const themeButton = document.getElementById("theme");
  let preference;
  try {
    preference = sessionStorage.getItem("appearance");
  } catch {
    /* Storage can be disabled. */
  }
  function theme() {
    const dark = preference ? preference === "dark" : appearance.matches;
    site.classList.toggle("dark", dark);
    themeButton.setAttribute("aria-label", dark ? "Switch to light mode" : "Switch to dark mode");
  }
  theme();
  appearance.addEventListener("change", theme);
  themeButton.onclick = () => {
    preference = site.classList.contains("dark") ? "light" : "dark";
    theme();
    try {
      sessionStorage.setItem("appearance", preference);
    } catch {
      /* The toggle still works on this page. */
    }
  };
  const menu = document.getElementById("menu");
  const links = document.getElementById("links");
  function toggleMenu(show) {
    menu.setAttribute("aria-expanded", String(show));
    links.classList.toggle("open", show);
  }
  menu.onclick = () => {
    const opening = !links.classList.contains("open");
    toggleMenu(opening);
    if (opening) links.querySelector("a").focus({preventScroll:true});
  };
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape" && links.classList.contains("open")) {
      toggleMenu(false);
      menu.focus();
    }
  });
  document.addEventListener("click", (e) => {
    if (!menu.contains(e.target)) toggleMenu(false);
  });
  document.addEventListener("focusin", (e) => {
    if (!e.target.closest("header")) toggleMenu(false);
  });

  // Slide the selected background from the previous control, even for different label widths.
  site.addEventListener(
    "click",
    (e) => {
      const button = e.target.closest(".switch>*,.examples button");
      if (!button || reduced.matches) return;
      const active = button.parentElement.querySelector("[aria-pressed=true],.active");
      if (!active || active === button) return;
      button.classList.add("sliding");
      const a = active.getBoundingClientRect(),
        b = button.getBoundingClientRect();
      button.style.setProperty("--dx", a.left - b.left + "px");
      button.style.setProperty("--ratio", String(a.width / b.width));
    },
    true,
  );
  for (const event of ["animationend", "animationcancel"]) {
    site.addEventListener(event, (e) => {
      if (e.animationName === "selection") e.target.classList.remove("sliding");
    });
  }

  // Language, setup and roadmap selectors are ordinary anchors before enhancement.
  // Nested targets such as /support#feedback-de must also open their parent panel.
  const selector = document.querySelector("[data-panels]");
  if (selector) {
    const tabs = [...selector.querySelectorAll("a")];
    const panels = tabs.map((a) => document.getElementById(a.hash.slice(1)));
    const defaultPanel = panels.find((p) => p.lang === document.documentElement.lang) || panels[0];
    function showPanel() {
      const target = document.getElementById(location.hash.slice(1));
      const selected = panels.find((p) => p.contains(target)) || defaultPanel;
      panels.forEach((p, i) => {
        p.hidden = p !== selected;
        tabs[i].classList.toggle("active", !p.hidden);
        if (p.hidden) tabs[i].removeAttribute("aria-current");
        else tabs[i].setAttribute("aria-current", "true");
      });
      if (target && selected.contains(target) && target !== selected) target.scrollIntoView();
    }
    selector.addEventListener("click", (e) => {
      const link = e.target.closest("a");
      if (!link || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
      e.preventDefault();
      if (link.hash !== location.hash) history.pushState(null, "", link.hash);
      showPanel();
    });
    showPanel();
    window.addEventListener("hashchange", showPanel);
  }

  // Keep the release generator and Atom feed on the same plain article markup.
  const search = document.getElementById("search");
  if (search) {
    const releases = [...document.querySelectorAll("article.release")].map((article, index) => {
      const details = document.createElement("details");
      const summary = document.createElement("summary");
      const heading = article.querySelector("h2");
      const time = heading.querySelector("time");
      if (time) heading.prepend(time);
      summary.append(heading);
      details.append(summary, ...article.childNodes);
      article.append(details);
      details.open = index === 0 || location.hash === "#" + article.id;
      return { article, details, heading };
    });
    function filter() {
      const q = search.value.toLowerCase().trim();
      let count = 0;
      releases.forEach(({ article, details, heading }, i) => {
        const header = heading.textContent.toLowerCase().includes(q);
        details
          .querySelectorAll("li")
          .forEach((li) => (li.hidden = !header && !li.textContent.toLowerCase().includes(q)));
        details
          .querySelectorAll(".kind")
          .forEach((k) => (k.hidden = !k.nextElementSibling.querySelector("li:not([hidden])")));
        article.hidden = !header && !details.querySelector("li:not([hidden])");
        details.open = !!q || i === 0 || location.hash === "#" + article.id;
        if (!article.hidden) count++;
      });
      document.getElementById("matches").textContent = q
        ? count
          ? count + " matching " + (count === 1 ? "build" : "builds")
          : "No matching updates. Try another word."
        : "";
    }
    search.hidden = false;
    search.addEventListener("input", filter);
    window.addEventListener("hashchange", () => {
      search.value = "";
      filter();
      document.querySelector("article:target")?.scrollIntoView();
    });
  }
  site.classList.add("js");
})();

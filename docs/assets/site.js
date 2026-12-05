/* iVM docs — one script, no build step.
   Fills the shared header/sidebar/pager, builds the on-this-page index,
   wires search, the theme switch and copy buttons. */

(function () {
  "use strict";

  var DOWNLOAD = "https://github.com/RunContainer-7/iVM/releases/download/v0.2.8/iVM-unsigned.ipa";
  var REPO = "https://github.com/RunContainer-7/iVM";
  var VERSION = "0.2.8";

  var PAGES = [
    { id: "index",          title: "Overview",       href: "index.html",           group: "Start here" },
    { id: "install",        title: "Install",        href: "install.html",         group: "Start here" },
    { id: "first-boot",     title: "First boot",     href: "first-boot.html",      group: "Start here" },
    { id: "console",        title: "The console",    href: "console.html",         group: "Using iVM" },
    { id: "machines",       title: "Machines",       href: "machines.html",        group: "Using iVM" },
    { id: "engines",        title: "Engines & modes",href: "engines.html",         group: "Inside" },
    { id: "architecture",   title: "Architecture",   href: "architecture.html",    group: "Inside" },
    { id: "limits",         title: "What it can't do", href: "limits.html",        group: "Inside" },
    { id: "troubleshooting",title: "Troubleshooting",href: "troubleshooting.html", group: "Help" },
    { id: "faq",            title: "FAQ",            href: "faq.html",             group: "Help" },
    { id: "roadmap",        title: "Roadmap",        href: "roadmap.html",         group: "Project" },
    { id: "changelog",      title: "Changelog",      href: "changelog.html",       group: "Project" }
  ];

  var page = document.body.getAttribute("data-page") || "index";

  /* ---------- tiny helpers ---------- */

  function el(tag, attrs, html) {
    var n = document.createElement(tag);
    if (attrs) Object.keys(attrs).forEach(function (k) { n.setAttribute(k, attrs[k]); });
    if (html != null) n.innerHTML = html;
    return n;
  }
  function slug(text) {
    return text.toLowerCase()
      .replace(/[^a-z0-9\s-]/g, "")
      .trim().replace(/\s+/g, "-").slice(0, 60);
  }
  function mount(name, node) {
    var slot = document.querySelector('[data-chrome="' + name + '"]');
    if (slot) slot.replaceWith(node);
  }

  var mark =
    '<svg width="24" height="24" viewBox="0 0 24 24" fill="none" aria-hidden="true">' +
      '<rect x="1.2" y="1.2" width="21.6" height="21.6" rx="6.2" fill="#0b0f11" stroke="#57f0b8" stroke-opacity=".55"/>' +
      '<rect x="6.4" y="6.4" width="11.2" height="11.2" rx="2.6" fill="#57f0b8" fill-opacity=".16" stroke="#57f0b8" stroke-width="1.3"/>' +
      '<rect x="9.6" y="9.6" width="4.8" height="4.8" rx="1.1" fill="#57f0b8"/>' +
    "</svg>";

  /* ---------- header ---------- */

  var hdr = el("header", { "class": "hdr" });
  hdr.innerHTML =
    '<button class="iconbtn burger" aria-label="Open navigation" aria-expanded="false" data-drawer-toggle>' +
      '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M4 7h16M4 12h16M4 17h16"/></svg>' +
    "</button>" +
    '<a class="brand" href="index.html">' + mark + "iVM" +
      '<span class="sub">docs</span></a>' +
    '<span class="pill">v' + VERSION + "</span>" +
    '<span class="hdr-spacer"></span>' +
    '<button class="searchbtn" data-search-open aria-label="Search the docs">' +
      '<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><circle cx="11" cy="11" r="7"/><path d="M20 20l-3.6-3.6"/></svg>' +
      '<span>Search</span><kbd>ctrl K</kbd>' +
    "</button>" +
    '<button class="iconbtn" data-theme-toggle aria-label="Switch theme" title="Switch theme">' +
      '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round"><circle cx="12" cy="12" r="4.2"/><path d="M12 2.5v2M12 19.5v2M2.5 12h2M19.5 12h2M5.2 5.2l1.4 1.4M17.4 17.4l1.4 1.4M18.8 5.2l-1.4 1.4M6.6 17.4l-1.4 1.4"/></svg>' +
    "</button>" +
    '<a class="hdr-cta" href="' + DOWNLOAD + '">' +
      '<svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.3" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3v12M7 10l5 5 5-5M4 21h16"/></svg>' +
      "<span>Get the IPA</span></a>";
  mount("header", hdr);

  /* ---------- sidebar ---------- */

  var side = el("nav", { "class": "side", "aria-label": "Documentation" });
  var groups = [];
  PAGES.forEach(function (p) {
    var g = groups.filter(function (x) { return x.name === p.group; })[0];
    if (!g) { g = { name: p.group, items: [] }; groups.push(g); }
    g.items.push(p);
  });
  side.innerHTML = groups.map(function (g) {
    return '<div class="navgroup"><h2>' + g.name + "</h2><ul>" +
      g.items.map(function (p) {
        return '<li><a href="' + p.href + '"' + (p.id === page ? ' aria-current="page"' : "") + ">" + p.title + "</a></li>";
      }).join("") + "</ul></div>";
  }).join("");
  mount("sidebar", side);

  var burger = hdr.querySelector("[data-drawer-toggle]");
  burger.addEventListener("click", function () {
    var open = document.body.getAttribute("data-drawer") === "open";
    document.body.setAttribute("data-drawer", open ? "" : "open");
    burger.setAttribute("aria-expanded", String(!open));
  });
  document.addEventListener("keydown", function (e) {
    if (e.key === "Escape" && document.body.getAttribute("data-drawer") === "open") {
      document.body.setAttribute("data-drawer", "");
      burger.setAttribute("aria-expanded", "false");
    }
  });

  /* ---------- theme ---------- */

  var root = document.documentElement;
  var saved = null;
  try { saved = localStorage.getItem("ivm-theme"); } catch (e) {}
  if (saved) root.setAttribute("data-theme", saved);

  hdr.querySelector("[data-theme-toggle]").addEventListener("click", function () {
    var isDark = root.getAttribute("data-theme") === "dark" ||
      (!root.getAttribute("data-theme") && window.matchMedia("(prefers-color-scheme: dark)").matches);
    var next = isDark ? "light" : "dark";
    root.setAttribute("data-theme", next);
    try { localStorage.setItem("ivm-theme", next); } catch (e) {}
  });

  /* ---------- headings: ids + anchors ---------- */

  var main = document.getElementById("main");
  var heads = [].slice.call(main.querySelectorAll("h2, h3"));
  heads.forEach(function (h) {
    if (!h.id) h.id = slug(h.textContent);
    var a = el("a", { "class": "anchor", href: "#" + h.id, "aria-label": "Link to this section" }, "#");
    h.appendChild(a);
  });

  /* ---------- table of contents ---------- */

  var tocSlot = document.querySelector('[data-chrome="toc"]');
  if (tocSlot) {
    var h2s = heads.filter(function (h) { return h.tagName === "H2"; });
    if (h2s.length > 1) {
      var toc = el("nav", { "class": "toc", "aria-label": "On this page" });
      var list = el("ul", null, h2s.map(function (h) {
        var children = [];
        var n = h.nextElementSibling;
        while (n && n.tagName !== "H2") {
          if (n.tagName === "H3") children.push(n);
          n = n.nextElementSibling;
        }
        return "<li><a href=\"#" + h.id + "\">" + h.textContent.replace("#", "") + "</a>" +
          (children.length ? "<ul>" + children.map(function (c) {
            return '<li><a href="#' + c.id + '">' + c.textContent.replace("#", "") + "</a></li>";
          }).join("") + "</ul>" : "") + "</li>";
      }).join(""));
      toc.innerHTML = "<h2>On this page</h2>";
      toc.appendChild(list);
      tocSlot.replaceWith(toc);

      var links = [].slice.call(toc.querySelectorAll("a"));
      if ("IntersectionObserver" in window) {
        var byId = {};
        links.forEach(function (a) { byId[a.getAttribute("href").slice(1)] = a; });
        var io = new IntersectionObserver(function (entries) {
          entries.forEach(function (en) {
            if (!en.isIntersecting) return;
            links.forEach(function (a) { a.classList.remove("active"); });
            var link = byId[en.target.id];
            if (link) link.classList.add("active");
          });
        }, { rootMargin: "-80px 0px -70% 0px" });
        heads.forEach(function (h) { io.observe(h); });
      }
    } else {
      tocSlot.remove();
    }
  }

  /* ---------- pager ---------- */

  var pagerSlot = document.querySelector('[data-chrome="pager"]');
  if (pagerSlot) {
    var i = PAGES.map(function (p) { return p.id; }).indexOf(page);
    var prev = PAGES[i - 1], next = PAGES[i + 1];
    var pager = el("nav", { "class": "pager", "aria-label": "Chapter navigation" });
    pager.innerHTML =
      (prev ? '<a href="' + prev.href + '"><span class="k">Previous</span><span class="t">' + prev.title + "</span></a>" : "<span></span>") +
      (next ? '<a class="next" href="' + next.href + '"><span class="k">Next</span><span class="t">' + next.title + "</span></a>" : "<span></span>");
    pagerSlot.replaceWith(pager);
  }

  /* ---------- copy buttons ---------- */

  [].slice.call(document.querySelectorAll("pre")).forEach(function (pre) {
    if (pre.querySelector(".copy")) return;
    var b = el("button", { "class": "copy", type: "button" }, "copy");
    b.addEventListener("click", function () {
      var text = pre.querySelector("code") ? pre.querySelector("code").innerText : pre.innerText;
      var done = function () { b.textContent = "copied"; setTimeout(function () { b.textContent = "copy"; }, 1400); };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(done, function () {});
      } else {
        var ta = el("textarea"); ta.value = text; document.body.appendChild(ta); ta.select();
        try { document.execCommand("copy"); done(); } catch (e) {}
        document.body.removeChild(ta);
      }
    });
    pre.appendChild(b);
  });

  /* ---------- search ---------- */

  var modal = el("div", { "class": "search-wrap", role: "dialog", "aria-modal": "true", "aria-label": "Search" });
  modal.innerHTML =
    '<div class="search-box">' +
      '<input type="search" placeholder="Search the docs — engines, ISO, JIT, sideloading…" aria-label="Search" autocomplete="off" spellcheck="false">' +
      '<ul class="results"></ul>' +
      '<div class="search-hint"><span>↑ ↓ to move</span><span>↵ to open</span><span>esc to close</span></div>' +
    "</div>";
  document.body.appendChild(modal);

  var input = modal.querySelector("input");
  var results = modal.querySelector(".results");
  var index = window.IVM_SEARCH || [];
  var sel = 0;

  function render(q) {
    var terms = q.toLowerCase().split(/\s+/).filter(Boolean);
    var hits = index.map(function (item) {
      var hay = (item.t + " " + (item.s || "") + " " + (item.k || "")).toLowerCase();
      var score = 0;
      for (var t = 0; t < terms.length; t++) {
        var at = hay.indexOf(terms[t]);
        if (at < 0) return null;
        score += at === 0 ? 3 : 1;
      }
      return { item: item, score: score };
    }).filter(Boolean).sort(function (a, b) { return b.score - a.score; }).slice(0, 9);

    sel = 0;
    results.innerHTML = hits.length
      ? hits.map(function (h, n) {
          return '<li><a href="' + h.item.u + '"' + (n === 0 ? ' class="sel"' : "") + ">" +
            '<div class="rh">' + h.item.t + '</div><div class="rp">' + (h.item.s || "") + "</div></a></li>";
        }).join("")
      : '<li class="empty">Nothing matched “' + q.replace(/</g, "&lt;") + "”. Try “ISO”, “JIT”, “sideload” or “console”.</li>";
  }

  function openSearch() {
    modal.setAttribute("open", "");
    input.value = "";
    render("");
    setTimeout(function () { input.focus(); }, 30);
  }
  function closeSearch() {
    modal.removeAttribute("open");
  }

  document.querySelectorAll("[data-search-open]").forEach(function (b) {
    b.addEventListener("click", openSearch);
  });
  modal.addEventListener("click", function (e) { if (e.target === modal) closeSearch(); });

  document.addEventListener("keydown", function (e) {
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "k") {
      e.preventDefault();
      modal.hasAttribute("open") ? closeSearch() : openSearch();
    }
    if (e.key === "/" && !modal.hasAttribute("open") && !/input|textarea/i.test(document.activeElement.tagName)) {
      e.preventDefault(); openSearch();
    }
    if (!modal.hasAttribute("open")) return;
    var items = [].slice.call(results.querySelectorAll("a"));
    if (e.key === "Escape") { e.preventDefault(); closeSearch(); }
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      if (!items.length) return;
      items[sel] && items[sel].classList.remove("sel");
      sel = (sel + (e.key === "ArrowDown" ? 1 : items.length - 1)) % items.length;
      items[sel].classList.add("sel");
      items[sel].scrollIntoView({ block: "nearest" });
    }
    if (e.key === "Enter" && items[sel]) { e.preventDefault(); location.href = items[sel].getAttribute("href"); }
  });

  input.addEventListener("input", function () { render(input.value.trim()); });
})();

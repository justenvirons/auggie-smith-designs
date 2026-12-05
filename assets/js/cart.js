/*
 * Cart, checkout and custom-order form behaviour.
 * The cart is a { productId: quantity } map in localStorage. Prices are
 * always read from data/catalog.json (and re-checked by the API), never
 * trusted from the browser.
 */
(function () {
  "use strict";

  var CFG = window.SITE_CONFIG || {};
  var KEY = "asd-cart-v1";
  var catalogPromise = null;

  // ── Storage ────────────────────────────────────────────────────────────────
  function readCart() {
    try { return JSON.parse(localStorage.getItem(KEY)) || {}; }
    catch (e) { return {}; }
  }
  function writeCart(cart) {
    localStorage.setItem(KEY, JSON.stringify(cart));
    updateBadge();
  }
  function cartCount(cart) {
    return Object.keys(cart).reduce(function (n, id) { return n + cart[id]; }, 0);
  }
  function addItem(id, qty) {
    var cart = readCart();
    cart[id] = Math.max(0, (cart[id] || 0) + qty);
    if (cart[id] === 0) delete cart[id];
    writeCart(cart);
  }

  function loadCatalog() {
    if (!catalogPromise) {
      catalogPromise = fetch(CFG.catalogUrl || "/data/catalog.json")
        .then(function (r) { return r.json(); });
    }
    return catalogPromise;
  }

  function money(cents) {
    return new Intl.NumberFormat("en-US", {
      style: "currency", currency: (CFG.currency || "usd").toUpperCase()
    }).format(cents / 100);
  }
  // Uploaded photo (assets/products/, managed in the CMS) or a placeholder.
  function img(p, w, h) {
    if (p.image) return "/assets/products/" + encodeURIComponent(p.image);
    return "https://picsum.photos/seed/" + encodeURIComponent(p.seed || p.id) + "/" + w + "/" + h;
  }
  function el(tag, attrs, children) {
    var node = document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (k) {
      if (k === "text") node.textContent = attrs[k];
      else node.setAttribute(k, attrs[k]);
    });
    (children || []).forEach(function (c) { node.appendChild(c); });
    return node;
  }

  // ── Navbar badge ───────────────────────────────────────────────────────────
  function updateBadge() {
    var link = document.querySelector('a.nav-link[href$="cart.html"]');
    if (!link) return;
    var badge = link.querySelector(".cart-count");
    if (!badge) {
      badge = el("span", { "class": "cart-count" });
      link.appendChild(badge);
    }
    var n = cartCount(readCart());
    badge.textContent = n > 0 ? String(n) : "";
  }

  // ── Shop: add to cart ──────────────────────────────────────────────────────
  function bindAddButtons() {
    document.querySelectorAll(".add-to-cart").forEach(function (btn) {
      btn.addEventListener("click", function () {
        addItem(btn.getAttribute("data-product-id"), 1);
        btn.classList.add("added");
        btn.textContent = "Added ✓";
        setTimeout(function () {
          btn.classList.remove("added");
          btn.textContent = "Add to Cart";
        }, 1400);
      });
    });
  }

  // ── Cart page ──────────────────────────────────────────────────────────────
  function renderCart() {
    var root = document.getElementById("cart-root");
    if (!root) return;
    var summary = document.getElementById("cart-summary");

    loadCatalog().then(function (catalog) {
      var byId = {};
      catalog.products.forEach(function (p) { byId[p.id] = p; });
      var cart = readCart();
      var ids = Object.keys(cart).filter(function (id) { return byId[id]; });

      root.innerHTML = "";
      if (ids.length === 0) {
        root.appendChild(el("p", { "class": "cart-empty", text: "Your cart is empty." }));
        summary.hidden = true;
        return;
      }

      var subtotal = 0;
      ids.forEach(function (id) {
        var p = byId[id], q = cart[id], line = p.price_cents * q;
        subtotal += line;
        var minus = el("button", { type: "button", "aria-label": "Remove one", text: "−" });
        var plus  = el("button", { type: "button", "aria-label": "Add one", text: "+" });
        minus.addEventListener("click", function () { addItem(id, -1); renderCart(); });
        plus.addEventListener("click",  function () { addItem(id, 1);  renderCart(); });
        root.appendChild(el("div", { "class": "cart-row" }, [
          el("img", { src: img(p, 240, 180), alt: p.name }),
          el("div", {}, [
            el("div", { "class": "cart-name", text: p.name }),
            el("div", { "class": "cart-unit", text: money(p.price_cents) + " each" })
          ]),
          el("div", { "class": "qty" }, [minus, el("span", { text: String(q) }), plus]),
          el("div", { "class": "cart-line-total", text: money(line) })
        ]));
      });

      document.getElementById("cart-subtotal").textContent = money(subtotal);
      summary.hidden = false;
    });
  }

  function bindCheckout() {
    var btn = document.getElementById("checkout-btn");
    if (!btn) return;
    var status = document.getElementById("checkout-status");

    btn.addEventListener("click", function () {
      var cart = readCart();
      var items = Object.keys(cart).map(function (id) { return { id: id, quantity: cart[id] }; });
      if (items.length === 0) return;

      if (CFG.checkoutMode !== "stripe") {
        localStorage.removeItem(KEY);
        window.location.href = "order-confirmed.html?demo=1";
        return;
      }

      btn.disabled = true;
      status.classList.remove("error");
      status.textContent = "Redirecting to secure checkout…";
      fetch(CFG.checkoutEndpoint, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ items: items })
      })
        .then(function (r) { return r.json().then(function (b) { return { ok: r.ok, body: b }; }); })
        .then(function (res) {
          if (!res.ok || !res.body.url) throw new Error(res.body.error || "Checkout failed");
          window.location.href = res.body.url;
        })
        .catch(function (err) {
          btn.disabled = false;
          status.classList.add("error");
          status.textContent = "Sorry, checkout is unavailable right now (" + err.message + ").";
        });
    });
  }

  // ── Order confirmed page ───────────────────────────────────────────────────
  function confirmPage() {
    var note = document.getElementById("demo-note");
    if (!note) return;
    var params = new URLSearchParams(window.location.search);
    if (params.get("demo") === "1") note.hidden = false;
    if (params.get("session_id")) { localStorage.removeItem(KEY); updateBadge(); }
  }

  // ── Custom order form ──────────────────────────────────────────────────────
  function bindCustomOrder() {
    var form = document.getElementById("custom-order-form");
    if (!form) return;
    var status = form.querySelector(".form-status");

    form.addEventListener("submit", function (e) {
      e.preventDefault();
      status.classList.remove("error");

      var firstBad = null;
      form.querySelectorAll("input, select, textarea").forEach(function (f) {
        var bad = !f.checkValidity();
        f.classList.toggle("invalid", bad);
        if (bad && !firstBad) firstBad = f;
      });
      if (firstBad) {
        status.classList.add("error");
        status.textContent = "Please fill in the highlighted fields.";
        firstBad.focus();
        return;
      }

      var data = {};
      new FormData(form).forEach(function (v, k) { data[k] = v; });

      var done = function () {
        form.reset();
        status.textContent = "Thanks! Your request is in. I’ll reply within two days.";
      };

      if (!CFG.customOrderEndpoint) { done(); return; }   // demo mode

      var submit = form.querySelector('button[type="submit"]');
      submit.disabled = true;
      fetch(CFG.customOrderEndpoint, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data)
      })
        .then(function (r) { if (!r.ok) throw new Error(r.status); done(); })
        .catch(function () {
          status.classList.add("error");
          status.textContent = "Something went wrong sending your request. Please try again or email me.";
        })
        .finally(function () { submit.disabled = false; });
    });
  }

  document.addEventListener("DOMContentLoaded", function () {
    updateBadge();
    bindAddButtons();
    renderCart();
    bindCheckout();
    confirmPage();
    bindCustomOrder();
  });
})();

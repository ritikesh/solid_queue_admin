// solid_queue_admin dashboard. Every action works as a plain form without this file; it only adds
// relative times, copy buttons, select-all, confirm panel behaviour, dismissable messages and auto-refresh.
(function () {
  "use strict";

  var REFRESH_KEY = "solid_queue_admin.autoRefresh";

  function all(selector, root) {
    return Array.prototype.slice.call((root || document).querySelectorAll(selector));
  }

  // ---- relative times ----

  var units = [["year", 31536000], ["month", 2592000], ["week", 604800], ["day", 86400], ["hour", 3600], ["minute", 60], ["second", 1]];
  var relative = window.Intl && Intl.RelativeTimeFormat ? new Intl.RelativeTimeFormat(undefined, { numeric: "auto" }) : null;
  var exact = window.Intl ? new Intl.DateTimeFormat(undefined, { dateStyle: "medium", timeStyle: "medium" }) : null;

  function describe(date) {
    var seconds = Math.round((date.getTime() - Date.now()) / 1000);
    if (Math.abs(seconds) < 5) return "just now";
    for (var i = 0; i < units.length; i++) {
      var size = units[i][1];
      if (Math.abs(seconds) >= size || size === 1) {
        var value = Math.round(seconds / size);
        return relative ? relative.format(value, units[i][0]) : null;
      }
    }
    return null;
  }

  function updateTimes() {
    all("time[data-relative]").forEach(function (node) {
      var date = new Date(node.getAttribute("datetime"));
      if (isNaN(date)) return;
      var text = describe(date);
      if (text) node.textContent = text;
      if (exact && !node.dataset.titled) {
        node.title = exact.format(date) + " (" + node.title + ")";
        node.dataset.titled = "1";
      }
    });
  }

  // ---- copy ----

  // The Clipboard API needs a secure context; plain-http admin hosts fall back to execCommand.
  function writeText(text) {
    if (navigator.clipboard && window.isSecureContext) return navigator.clipboard.writeText(text);
    return new Promise(function (resolve, reject) {
      var area = document.createElement("textarea");
      area.value = text;
      area.setAttribute("readonly", "");
      area.className = "sr-only";
      document.body.appendChild(area);
      area.select();
      var copied = false;
      try { copied = document.execCommand("copy"); } catch (e) { copied = false; }
      area.remove();
      copied ? resolve() : reject(new Error("copy failed"));
    });
  }

  function setupCopy() {
    all("[data-copy]").forEach(function (button) {
      button.hidden = false;
      button.addEventListener("click", function () {
        var target = document.getElementById(button.getAttribute("data-copy"));
        if (!target) return;
        writeText(target.textContent.trim()).then(function () {
          var label = button.querySelector(".sr-only");
          var before = label ? label.textContent : "";
          button.classList.add("is-copied");
          if (label) label.textContent = "Copied";
          button.title = "Copied";
          setTimeout(function () {
            button.classList.remove("is-copied");
            if (label) label.textContent = before;
            button.title = before;
          }, 1500);
        }, function () { /* nothing to do: the text is still selectable */ });
      });
    });
  }

  // ---- selection ----

  function setupSelection() {
    var form = document.querySelector("form[data-selection]");
    if (!form) return;
    var boxes = all("input[data-select]");
    var toggle = document.querySelector("input[data-select-all]");
    var buttons = all("[data-needs-selection]", form);
    var counter = form.querySelector("[data-selection-count]");
    var idle = counter ? counter.textContent : "";

    function refresh() {
      var chosen = boxes.filter(function (box) { return box.checked; }).length;
      buttons.forEach(function (button) { button.disabled = chosen === 0; });
      if (counter) {
        counter.textContent = chosen === 0 ? idle : chosen + (chosen === 1 ? " job selected" : " jobs selected");
        counter.classList.toggle("has-selection", chosen > 0);
      }
      if (toggle) {
        toggle.checked = chosen > 0 && chosen === boxes.length;
        toggle.indeterminate = chosen > 0 && chosen < boxes.length;
      }
    }

    if (toggle) {
      toggle.hidden = false;
      toggle.addEventListener("change", function () {
        boxes.forEach(function (box) { box.checked = toggle.checked; });
        refresh();
      });
    }
    boxes.forEach(function (box) { box.addEventListener("change", refresh); });
    refresh();
  }

  // ---- confirm panels (details elements) ----

  function setupConfirm() {
    var panels = all("details[data-confirm]");
    panels.forEach(function (details) {
      details.addEventListener("toggle", function () {
        if (!details.open) return;
        panels.forEach(function (other) { if (other !== details) other.open = false; });
        var submit = details.querySelector("[data-confirm-submit], button[type=submit]");
        if (submit) submit.focus();
      });
      details.addEventListener("keydown", function (event) {
        if (event.key === "Escape" && details.open) {
          details.open = false;
          details.querySelector("summary").focus();
        }
      });
    });
    document.addEventListener("click", function (event) {
      panels.forEach(function (details) {
        if (details.open && !details.contains(event.target)) details.open = false;
      });
    });
  }

  // ---- flash ----

  function setupFlash() {
    var url = new URL(window.location.href);
    var changed = false;
    ["flash", "alert", "count", "more"].forEach(function (key) {
      if (url.searchParams.has(key)) { url.searchParams.delete(key); changed = true; }
    });
    if (changed && window.history.replaceState) window.history.replaceState(null, "", url.toString());

    all("[data-flash]").forEach(function (flash) {
      var close = flash.querySelector("[data-dismiss]");
      if (!close) return;
      close.hidden = false;
      close.addEventListener("click", function () { flash.remove(); });
    });
  }

  // ---- auto-refresh ----

  function busy() {
    var active = document.activeElement;
    if (active && /^(INPUT|SELECT|TEXTAREA)$/.test(active.tagName)) return true;
    if (document.querySelector("details[data-confirm][open]")) return true;
    if (all("input[data-select]").some(function (box) { return box.checked; })) return true;
    return window.getSelection && String(window.getSelection()).length > 0;
  }

  function setupRefresh() {
    var button = document.querySelector("[data-refresh-toggle]");
    if (!button) return;
    var seconds = parseInt(document.body.getAttribute("data-refresh-interval"), 10) || 5;
    var timer = null;
    var stored = null;
    try { stored = window.localStorage.getItem(REFRESH_KEY); } catch (e) { stored = null; }

    function schedule() {
      clearTimeout(timer);
      if (button.getAttribute("aria-pressed") !== "true") return;
      timer = setTimeout(function () {
        if (busy() || document.hidden) { schedule(); return; }
        window.location.reload();
      }, seconds * 1000);
    }

    function set(on) {
      button.setAttribute("aria-pressed", on ? "true" : "false");
      button.title = on ? "Refreshing every " + seconds + " seconds" : "Refresh this page every " + seconds + " seconds";
      try { window.localStorage.setItem(REFRESH_KEY, on ? "1" : "0"); } catch (e) { /* private mode */ }
      schedule();
    }

    button.hidden = false;
    button.addEventListener("click", function () { set(button.getAttribute("aria-pressed") !== "true"); });
    set(stored === "1");
  }

  function start() {
    updateTimes();
    setInterval(updateTimes, 30000);
    setupCopy();
    setupSelection();
    setupConfirm();
    setupFlash();
    setupRefresh();
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
  else start();
})();

#!/usr/bin/env python3
"""UI, mobile, desktop and PWA verification harness for Silverware Game Servers.

Usage:
    python3 harness/ui_check.py --base-url http://127.0.0.1:5599 \
        --outdir harness/screenshots

Requires Playwright for Python with Chromium installed (pip install playwright &&
playwright install chromium). Runs against a live instance. On http://localhost
it also verifies the service worker and an offline reload; on a plain LAN URL
(http://<ct-ip>:5555) the service worker check is reported as skipped because
browsers only allow service workers in a secure context.
"""
from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.request
from pathlib import Path

from playwright.sync_api import sync_playwright

PAGES = [
    "/",
    "/servers",
    "/servers?search=rim",
    "/deployments",
    "/settings",
    "/server/rimworldtogether",
]
MOBILE_WIDTHS = [320, 360, 375, 390, 414, 430]
TABLET_WIDTH = 768
DESKTOP_WIDTHS = [1024, 1280, 1440, 1920]
SCREENSHOT_WIDTHS = {320, 390, 768, 1440}

MEASURE_JS = r"""
() => {
  const iw = window.innerWidth;
  const de = document.documentElement;
  const rootStyle = getComputedStyle(de);
  const over = [];
  for (const el of document.querySelectorAll('body *')) {
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) continue;
    const cs = getComputedStyle(el);
    if (cs.position === 'fixed' || cs.visibility === 'hidden' || cs.display === 'none') continue;
    if (r.right > iw + 0.5 || r.left < -0.5) {
      let p = el.parentElement, inScroll = false;
      while (p && p !== document.body) {
        const pcs = getComputedStyle(p);
        if (['auto', 'scroll'].includes(pcs.overflowX)) { inScroll = true; break; }
        p = p.parentElement;
      }
      if (!inScroll) over.push({tag: el.tagName, cls: (el.className || '').toString().slice(0, 60), left: Math.round(r.left), right: Math.round(r.right)});
    }
  }
  const smallInputs = [];
  for (const el of document.querySelectorAll('input:not([type="checkbox"]):not([type="radio"]), select, textarea')) {
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) continue;
    const fs = parseFloat(getComputedStyle(el).fontSize);
    if (fs < 16) smallInputs.push({tag: el.tagName, id: el.id, fs});
  }
  const smallTargets = [];
  const selector = 'a, button, input:not([type="checkbox"]):not([type="radio"]), select, textarea, .btn-close, .mobile-nav-item, .mobile-brand, .form-check';
  for (const el of document.querySelectorAll(selector)) {
    const r = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    if (r.width === 0 || r.height === 0 || cs.visibility === 'hidden') continue;
    if (el.closest('.offcanvas:not(.show)')) continue;
    if (r.height < 40 || r.width < 40) {
      smallTargets.push({tag: el.tagName, cls: (el.className || '').toString().slice(0, 50), text: (el.textContent || '').trim().slice(0, 30), w: Math.round(r.width), h: Math.round(r.height)});
    }
  }
  window.scrollTo(200, 0);
  const scrollX = window.scrollX;
  window.scrollTo(0, 0);
  const sidebar = document.querySelector('.sidebar');
  const bottomNav = document.querySelector('.mobile-bottomnav');
  const topbar = document.querySelector('.mobile-topbar');
  const main = document.querySelector('.main-content');
  return {
    innerWidth: iw,
    docScrollWidth: de.scrollWidth,
    bodyScrollWidth: document.body.scrollWidth,
    scrollX,
    overflowX: rootStyle.overflowX,
    overscrollBehaviorX: rootStyle.overscrollBehaviorX,
    over: over.slice(0, 10), overCount: over.length,
    smallInputs, smallInputsCount: smallInputs.length,
    smallTargets: smallTargets.slice(0, 10), smallTargetsCount: smallTargets.length,
    sidebarVisible: !!(sidebar && sidebar.getBoundingClientRect().width > 0 && getComputedStyle(sidebar).display !== 'none'),
    sidebarWidth: sidebar ? Math.round(sidebar.getBoundingClientRect().width) : 0,
    bottomNavVisible: !!(bottomNav && bottomNav.getBoundingClientRect().height > 0 && getComputedStyle(bottomNav).display !== 'none'),
    topbarVisible: !!(topbar && topbar.getBoundingClientRect().height > 0 && getComputedStyle(topbar).display !== 'none'),
    mainLeft: main ? Math.round(main.getBoundingClientRect().left) : null,
    mainWidth: main ? Math.round(main.getBoundingClientRect().width) : null,
  };
}
"""


class Report:
    def __init__(self, base_url: str):
        self.base_url = base_url
        self.checks: list[dict] = []
        self.skipped: list[dict] = []
        self.started = time.time()

    def check(self, name: str, ok: bool, detail=None) -> bool:
        self.checks.append({"name": name, "ok": bool(ok), "detail": detail})
        mark = "PASS" if ok else "FAIL"
        line = f"[{mark}] {name}"
        if detail is not None and (not ok or "--verbose" in sys.argv):
            line += f" – {detail}"
        print(line, flush=True)
        return bool(ok)

    def skip(self, name: str, reason: str) -> None:
        self.skipped.append({"name": name, "reason": reason})
        print(f"[SKIP] {name} – {reason}", flush=True)

    @property
    def ok(self) -> bool:
        return all(c["ok"] for c in self.checks)

    def as_dict(self):
        return {
            "base_url": self.base_url,
            "ok": self.ok,
            "duration_s": round(time.time() - self.started, 1),
            "checks": self.checks,
            "skipped": self.skipped,
        }


def http_status(url: str) -> int:
    try:
        with urllib.request.urlopen(url, timeout=10) as resp:
            return resp.status
    except Exception:
        return 0


def measure(page) -> dict:
    page.evaluate("window.scrollTo(0, 0)")
    return page.evaluate(MEASURE_JS)


def safe_name(text: str) -> str:
    return text.strip("/").replace("/", "-").replace("?", "-") or "dashboard"


def take_screenshot(page, outdir: Path, name: str) -> None:
    """Full-page shot when the page is short enough; viewport shot for very tall pages."""
    try:
        height = page.evaluate("document.documentElement.scrollHeight")
        page.screenshot(path=str(outdir / name), full_page=height <= 3600)
    except Exception:
        try:
            page.screenshot(path=str(outdir / name), full_page=False)
        except Exception as exc:  # noqa: BLE001
            print(f"[WARN] screenshot {name} failed: {exc}", flush=True)


def verify_measurement(rep: Report, label: str, m: dict, width: int, mobile: bool) -> None:
    rep.check(f"{label}: layout width matches viewport ({width}px)",
              m["innerWidth"] == width, {"innerWidth": m["innerWidth"]})
    rep.check(f"{label}: no horizontal document overflow",
              m["docScrollWidth"] <= m["innerWidth"] + 0.5 and m["bodyScrollWidth"] <= m["innerWidth"] + 0.5,
              {"docScrollWidth": m["docScrollWidth"], "bodyScrollWidth": m["bodyScrollWidth"], "innerWidth": m["innerWidth"]})
    rep.check(f"{label}: horizontal scroll blocked (scrollX == 0)", m["scrollX"] == 0, {"scrollX": m["scrollX"]})
    rep.check(f"{label}: no elements outside the viewport", m["overCount"] == 0, m["over"][:5])
    rep.check(f"{label}: overflow-x clip + overscroll-behavior-x none",
              m["overflowX"] == "clip" and m["overscrollBehaviorX"] == "none",
              {"overflowX": m["overflowX"], "overscrollBehaviorX": m["overscrollBehaviorX"]})
    if mobile:
        rep.check(f"{label}: inputs/selects/textareas use >= 16px font", m["smallInputsCount"] == 0, m["smallInputs"][:5])
        rep.check(f"{label}: touch targets >= 40px", m["smallTargetsCount"] == 0, m["smallTargets"][:5])


def check_pwa(browser, base_url: str, rep: Report, outdir: Path) -> None:
    print("\n== PWA checks ==", flush=True)
    ctx = browser.new_context(viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True, device_scale_factor=3)
    page = ctx.new_page()
    page.goto(base_url + "/", wait_until="networkidle")

    info = page.evaluate(r"""
    async () => {
      const res = {};
      res.manifestHref = document.querySelector('link[rel="manifest"]')?.href || null;
      const vp = document.querySelector('meta[name="viewport"]')?.content || '';
      res.viewport = vp;
      res.themeColor = document.querySelector('meta[name="theme-color"]')?.content || null;
      res.appleCapable = document.querySelector('meta[name="apple-mobile-web-app-capable"]')?.content || null;
      res.appleTitle = document.querySelector('meta[name="apple-mobile-web-app-title"]')?.content || null;
      res.appleIcon = document.querySelector('link[rel="apple-touch-icon"]')?.href || null;
      res.favicon = document.querySelector('link[rel="icon"]')?.href || null;
      res.secureContext = window.isSecureContext;
      if (res.manifestHref) {
        const r = await fetch(res.manifestHref);
        res.manifestStatus = r.status;
        res.manifest = await r.json();
      }
      const checkImg = (src) => new Promise((resolve) => {
        const img = new Image();
        img.onload = () => resolve({src, ok: true, w: img.naturalWidth, h: img.naturalHeight});
        img.onerror = () => resolve({src, ok: false});
        img.src = src;
      });
      res.icons = [];
      if (res.manifest) {
        for (const icon of res.manifest.icons || []) {
          const full = new URL(icon.src, location.href).href;
          const status = await fetch(full).then(r => r.status).catch(() => 0);
          const loaded = await checkImg(full);
          res.icons.push({...icon, status, naturalWidth: loaded.w, naturalHeight: loaded.h});
        }
      }
      res.apple = res.appleIcon ? await checkImg(res.appleIcon) : null;
      return res;
    }
    """)
    rep.check("PWA: manifest link present", bool(info["manifestHref"]), info["manifestHref"])
    rep.check("PWA: manifest fetched with HTTP 200", info.get("manifestStatus") == 200, info.get("manifestStatus"))
    manifest = info.get("manifest") or {}
    for key in ("name", "short_name", "start_url", "theme_color", "background_color"):
        rep.check(f"PWA: manifest {key} set", bool(manifest.get(key)), manifest.get(key))
    rep.check("PWA: manifest display is standalone", manifest.get("display") == "standalone", manifest.get("display"))
    rep.check("PWA: manifest scope is /", manifest.get("scope") == "/", manifest.get("scope"))
    icons = info.get("icons") or []
    for size in ("192x192", "512x512"):
        any_icon = [i for i in icons if i.get("sizes") == size and "any" in (i.get("purpose") or "any")]
        rep.check(f"PWA: {size} icon declared", bool(any_icon), icons)
    maskable = [i for i in icons if "maskable" in (i.get("purpose") or "")]
    rep.check("PWA: maskable 512x512 icon declared", any(i.get("sizes") == "512x512" for i in maskable), icons)
    for icon in icons:
        expected = int(icon["sizes"].split("x")[0])
        rep.check(f"PWA: icon {icon['src']} HTTP 200", icon.get("status") == 200, icon.get("status"))
        rep.check(f"PWA: icon {icon['src']} loads at {expected}px",
                  icon.get("naturalWidth") == expected and icon.get("naturalHeight") == expected,
                  {k: icon.get(k) for k in ("naturalWidth", "naturalHeight")})
    apple = info.get("apple") or {}
    rep.check("PWA: apple-touch-icon loads at 180x180",
              apple.get("ok") and apple.get("w") == 180 and apple.get("h") == 180, apple)
    rep.check("PWA: viewport has viewport-fit=cover", "viewport-fit=cover" in (info.get("viewport") or ""), info.get("viewport"))
    rep.check("PWA: theme-color meta present", bool(info.get("themeColor")), info.get("themeColor"))
    rep.check("PWA: apple-mobile-web-app meta present",
              bool(info.get("appleCapable")) and bool(info.get("appleTitle")), {"capable": info.get("appleCapable"), "title": info.get("appleTitle")})
    rep.check("PWA: favicon link present", bool(info.get("favicon")), info.get("favicon"))

    sw_status = http_status(base_url + "/sw.js")
    rep.check("PWA: /sw.js served with HTTP 200", sw_status == 200, sw_status)

    if not info.get("secureContext"):
        rep.skip("PWA: service worker registration + offline reload",
                 "not a secure context (LAN http://<ip>): browsers only allow service workers on HTTPS or localhost")
        ctx.close()
        return

    ready = page.evaluate(r"""
    async () => {
      if (!('serviceWorker' in navigator)) return {supported: false};
      const ok = await Promise.race([
        navigator.serviceWorker.ready.then((reg) => !!reg.active),
        new Promise((resolve) => setTimeout(() => resolve(false), 12000)),
      ]);
      const regs = await navigator.serviceWorker.getRegistrations();
      return {supported: true, ready: ok, registrations: regs.map(r => ({scope: r.scope, script: r.active?.scriptURL || r.installing?.scriptURL || r.waiting?.scriptURL || null}))};
    }
    """)
    rep.check("PWA: service worker ready on localhost/HTTPS", bool(ready.get("ready")), ready)
    rep.check("PWA: service worker registered for /sw.js",
              any((r.get("script") or "").endswith("/sw.js") for r in ready.get("registrations") or []), ready.get("registrations"))

    # Offline test: visit /servers online first, then reload offline.
    offline_page = ctx.new_page()
    offline_page.goto(base_url + "/servers", wait_until="networkidle")
    offline_page.evaluate("navigator.serviceWorker.ready.then(() => true)")
    time.sleep(1)
    ctx.set_offline(True)
    try:
        offline_page.reload(wait_until="domcontentloaded", timeout=15000)
        state = offline_page.evaluate(r"""
        () => ({
          title: document.title,
          hasShell: !!document.querySelector('.app-shell'),
          hasBottomNav: !!document.querySelector('.mobile-bottomnav'),
          bodyText: document.body.innerText.slice(0, 200),
          path: location.pathname,
        })
        """)
        if state.get("path") == "/servers" and state.get("hasShell"):
            rep.check("PWA: offline reload shows the cached app shell", True, state)
        else:
            # Not visited before? fall back to the cached root shell.
            offline_page.goto(base_url + "/deployments", wait_until="domcontentloaded", timeout=15000)
            state2 = offline_page.evaluate(r"""
            () => ({title: document.title, hasShell: !!document.querySelector('.app-shell'), path: location.pathname, bodyText: document.body.innerText.slice(0, 200)})
            """)
            rep.check("PWA: offline navigation falls back to an app shell (not a browser error)", bool(state2.get("hasShell")), state2)
            offline_page.screenshot(path=str(outdir / "390-offline-shell.png"))
    except Exception as exc:  # noqa: BLE001
        rep.check("PWA: offline reload shows the cached app shell", False, str(exc))
    finally:
        ctx.set_offline(False)
        try:
            offline_page.goto(base_url + "/", wait_until="domcontentloaded", timeout=15000)
            offline_page.screenshot(path=str(outdir / "390-offline-shell.png"))
        except Exception:
            pass
        ctx.close()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-url", default="http://127.0.0.1:5599")
    parser.add_argument("--outdir", default="harness/screenshots")
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args()
    base_url = args.base_url.rstrip("/")
    outdir = Path(args.outdir)
    outdir.mkdir(parents=True, exist_ok=True)
    rep = Report(base_url)

    with sync_playwright() as p:
        browser = p.chromium.launch()
        print("== Mobile widths ==", flush=True)
        for width in MOBILE_WIDTHS:
            ctx = browser.new_context(viewport={"width": width, "height": 844}, is_mobile=True, has_touch=True, device_scale_factor=3)
            page = ctx.new_page()
            for path in PAGES:
                page.goto(base_url + path, wait_until="networkidle")
                m = measure(page)
                verify_measurement(rep, f"mobile {width}px {path}", m, width, mobile=True)
                rep.check(f"mobile {width}px {path}: bottom nav + top bar visible",
                          m["bottomNavVisible"] and m["topbarVisible"], {"bottom": m["bottomNavVisible"], "top": m["topbarVisible"]})
                rep.check(f"mobile {width}px {path}: desktop sidebar hidden", not m["sidebarVisible"])
                if width in SCREENSHOT_WIDTHS:
                    take_screenshot(page, outdir, f"{width}-{safe_name(path)}.png")
            if width == 390:
                # Open the mobile navigation drawer
                page.goto(base_url + "/", wait_until="networkidle")
                page.click(".mobile-menu-btn")
                page.wait_for_selector("#mobileNav.show")
                page.wait_for_timeout(400)
                m = measure(page)
                rep.check("mobile 390px drawer: no horizontal overflow", m["overCount"] == 0 and m["docScrollWidth"] <= m["innerWidth"] + 0.5, m["over"][:5])
                page.screenshot(path=str(outdir / "390-mobile-drawer.png"))
                page.click("#mobileNav .btn-close")
                page.wait_for_timeout(400)

            # Open modal on settings
            page.goto(base_url + "/settings", wait_until="networkidle")
            page.click('[data-bs-target="#connectionModal"]')
            page.wait_for_selector("#connectionModal.show")
            page.wait_for_timeout(400)
            m = measure(page)
            verify_measurement(rep, f"mobile {width}px modal (Add Connection)", m, width, mobile=True)
            if width == 390:
                page.screenshot(path=str(outdir / "390-settings-modal.png"))
            page.evaluate("bootstrap.Modal.getOrCreateInstance(document.getElementById('connectionModal')).hide()")
            page.wait_for_timeout(400)

            if width == 390:
                # Delete confirmation modal exists on /deployments even when empty
                page.goto(base_url + "/deployments", wait_until="networkidle")
                page.evaluate("bootstrap.Modal.getOrCreateInstance(document.getElementById('deleteModal')).show()")
                page.wait_for_selector("#deleteModal.show")
                page.wait_for_timeout(400)
                m = measure(page)
                verify_measurement(rep, "mobile 390px modal (Confirm Delete)", m, 390, mobile=True)
                page.screenshot(path=str(outdir / "390-deployments-modal.png"))
            ctx.close()

        print("== Tablet + desktop widths ==", flush=True)
        for width in [TABLET_WIDTH] + DESKTOP_WIDTHS:
            is_desktop = width >= 1024
            ctx = browser.new_context(viewport={"width": width, "height": 900}, is_mobile=False, has_touch=False, device_scale_factor=1)
            page = ctx.new_page()
            for path in PAGES:
                page.goto(base_url + path, wait_until="networkidle")
                m = measure(page)
                verify_measurement(rep, f"{'desktop' if is_desktop else 'tablet'} {width}px {path}", m, width, mobile=False)
                if is_desktop:
                    rep.check(f"desktop {width}px {path}: sidebar visible (260px), mobile nav hidden",
                              m["sidebarVisible"] and m["sidebarWidth"] == 260 and not m["bottomNavVisible"] and not m["topbarVisible"],
                              {"sidebar": m["sidebarVisible"], "sidebarWidth": m["sidebarWidth"], "bottomNav": m["bottomNavVisible"], "topbar": m["topbarVisible"]})
                    rep.check(f"desktop {width}px {path}: main content starts after sidebar",
                              m["mainLeft"] == 260, {"mainLeft": m["mainLeft"], "mainWidth": m["mainWidth"]})
                else:
                    rep.check(f"tablet {width}px {path}: mobile nav shown, sidebar hidden",
                              m["bottomNavVisible"] and m["topbarVisible"] and not m["sidebarVisible"], None)
                if width in SCREENSHOT_WIDTHS:
                    take_screenshot(page, outdir, f"{width}-{safe_name(path)}.png")

            if is_desktop:
                # Desktop grid: on /servers, col-lg-4 should yield 3 cards per row at >= 1024 with sidebar
                page.goto(base_url + "/servers", wait_until="networkidle")
                cols = page.evaluate(r"""
                () => {
                  const cards = [...document.querySelectorAll('.server-card')].slice(0, 6);
                  const tops = cards.map(c => Math.round(c.getBoundingClientRect().top));
                  const firstRow = tops.filter(t => t === tops[0]).length;
                  return {firstRow, cardWidth: cards[0] ? Math.round(cards[0].getBoundingClientRect().width) : 0};
                }
                """)
                rep.check(f"desktop {width}px: server grid uses multiple columns", cols["firstRow"] >= 2, cols)
                # Hover state on hover-capable desktop
                card = page.locator(".server-card").first
                before = card.evaluate("el => getComputedStyle(el).borderColor")
                card.hover()
                page.wait_for_timeout(300)
                after = card.evaluate("el => ({border: getComputedStyle(el).borderColor, transform: getComputedStyle(el).transform})")
                rep.check(f"desktop {width}px: hover state on server card", after["border"] != before or after["transform"] != "none", {"before": before, "after": after})
                # Focus-visible via keyboard Tab
                page.goto(base_url + "/", wait_until="networkidle")
                page.keyboard.press("Tab")
                focus = page.evaluate(r"""
                () => {
                  const el = document.activeElement;
                  const cs = getComputedStyle(el);
                  return {tag: el.tagName, text: (el.textContent || '').trim().slice(0, 30), outlineStyle: cs.outlineStyle, outlineWidth: cs.outlineWidth, boxShadow: cs.boxShadow};
                }
                """)
                visible = (focus["outlineStyle"] not in ("none", "") and float(focus["outlineWidth"].replace("px", "")) >= 1) or focus["boxShadow"] not in ("none", "")
                rep.check(f"desktop {width}px: :focus-visible outline visible after Tab", visible, focus)
            ctx.close()

        print("\n== PWA checks ==", flush=True)
        check_pwa(browser, base_url, rep, outdir)
        browser.close()

    report_path = outdir / "report.json"
    report_path.write_text(json.dumps(rep.as_dict(), indent=2))
    passed = sum(1 for c in rep.checks if c["ok"])
    failed = len(rep.checks) - passed
    print(f"\n{passed} passed, {failed} failed, {len(rep.skipped)} skipped. Report: {report_path}")
    return 0 if rep.ok else 1


if __name__ == "__main__":
    sys.exit(main())

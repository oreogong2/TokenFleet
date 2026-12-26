"""Run inside a guarded Playwright test, with a local static demo server."""
import os
from pathlib import Path
import sys

from playwright.sync_api import sync_playwright

base = "http://127.0.0.1:" + str(int(sys.argv[1])) + "/?demo=1#/rank/p/"
artifacts = Path(sys.argv[2])
artifacts.mkdir(parents=True, exist_ok=True)
with sync_playwright() as browser:
    context = browser.chromium.launch_persistent_context(
        user_data_dir=os.environ["PW_TEST_PROFILE"],
        executable_path=os.environ["PW_TEST_BROWSER_EXECUTABLE"], headless=True)
    try:
        page = context.new_page()
        page.set_default_timeout(6000)
        errors = []
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.goto(base + "demo-1?period=year", wait_until="networkidle")
        assert page.locator(".yr-chart button").count() == 12, page.locator("body").inner_text()[:180]
        assert not page.locator("[data-community-action=share-year]").count()
        page.goto(base + "demo-1?share_grant=demo_community_share_grant_0123456789_abcdefghijklmnop", wait_until="networkidle")
        page.get_by_text("年度报告", exact=True).click()
        page.get_by_text("生成年度分享图", exact=True).wait_for()
        assert "share_grant" not in page.url
        for width in (1140, 390, 320):
            page.set_viewport_size({"width":width, "height":920})
            page.wait_for_load_state("networkidle")
            page.screenshot(path=str(artifacts / f"year-{width}.png"), full_page=True)
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), width
        page.locator("[data-month='4']").click()
        assert "5月" in page.locator(".yr-readout").inner_text()
        page.get_by_text("去年", exact=True).click()
        page.get_by_text("2025 年度 AI 使用报告", exact=True).wait_for()
        page.get_by_text("今年", exact=True).click()
        page.get_by_text("2026 年度 AI 使用报告", exact=True).wait_for()
        page.get_by_text("生成年度分享图", exact=True).click()
        page.locator(".community-poster-modal canvas").wait_for()
        with page.expect_download() as received:
            page.get_by_text("保存图片", exact=True).click()
        png = artifacts / "year-poster.png"
        received.value.save_as(png)
        assert png.read_bytes()[:8] == bytes.fromhex("89504e470d0a1a0a")
        page.keyboard.press("Escape")
        page.goto(base + "demo-2?period=year", wait_until="networkidle")
        page.locator(".yr-paper").wait_for()
        assert not page.locator("[data-community-action=share-year]").count()
        # The Windows dashboard receives alphabetically serialized keys. Run its
        # real assets with the local page's inline-style restrictions.
        windows = Path(__file__).resolve().parents[2] / "clients" / "windows" / "web"
        def respond(route):
            path = route.request.url.split("/")[3]
            if path in ("index.html","app.js","styles.css"):
                route.fulfill(path=windows / path,
                              headers={"Content-Security-Policy":"default-src 'self'; style-src 'self'"})
            elif route.request.url.endswith("/api/local"):
                values = {name:100 for name in "ABCDEFGH"}
                values["ZCode"] = 1_000_000
                route.fulfill(json={"today":{"total_tokens":0}, "week":{"total_tokens":1_000_800,
                    "tools":values,"models":values},"experimental":{"enabled":False,"sources":{},"scan_paths":{}},
                    "cursor":{"imported":False}, "sync":{"mode":"login"}, "privacy":"demo"})
            else:
                route.fulfill(json={})
        page.route("http://windows.test/**", respond)
        page.goto("http://windows.test/index.html", wait_until="networkidle")
        for kind in ("tools","models"):
            bars = page.locator("#" + kind + " .bar")
            assert bars.count() == 9 and "ZCode" in bars.first.inner_text()
            assert bars.first.locator("progress").evaluate("(p) => p.position") == 1
        assert "登录启动" in page.locator("#sync-error").inner_text()
        assert not errors, errors
        print("Annual report, viewer boundary, mobile layout and PNG verified")
    finally:
        context.close()

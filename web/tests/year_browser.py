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
        assert page.locator(".yr-page .community-toast").count() == 1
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
        page.goto("http://127.0.0.1:" + sys.argv[1] + "/?demo=1#/install", wait_until="networkidle")
        panel = page.locator(".source-setup")
        panel.wait_for()
        assert "install_from_source.sh" in panel.locator("pre").text_content()
        panel.get_by_text("Windows",exact=True).click()
        assert "install.ps1" in panel.locator("pre").text_content()
        assert not panel.locator("pre").is_visible()
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        panel.screenshot(path=str(artifacts / "install-mobile.png"))
        # The Windows dashboard receives alphabetically serialized keys. Run its
        # real assets with the local page's inline-style restrictions.
        windows = Path(__file__).resolve().parents[2] / "clients" / "windows" / "web"
        sync_attempts = []
        def respond(route):
            path = route.request.url.split("/")[3]
            if path in ("index.html","app.js","styles.css"):
                route.fulfill(path=windows / path,
                              headers={"Content-Security-Policy":"default-src 'self'; style-src 'self'"})
            elif route.request.url.endswith("/api/version"):
                route.fulfill(json={"current":"0.1.0-beta.18","version":"0.1.0-beta.19","available":True,"commit":"a"*40})
            elif route.request.url.endswith("/api/personal"):
                route.fulfill(json={"through":"2026-12-26","first_day":"2026-01-10","week":"2000","prior_week":"1000",
                    "fastest_model":"model-a","gain":"1000","year":"300000","prior_year":"90000","daily_average":"700",
                    "cache_tenths":435,"active_days":21,
                    "devices":[{"label":name,"today":"1000","last30":"20000","year":"150000","active":True,
                                "current":name=="Windows 1","last_upload":"2026-12-25T16:00:00Z"} for name in ("Windows 1","Mac 1")],
                    "months":[{"month":i+1,"current":"25000","previous":"7500"} for i in range(12)]})
            elif route.request.url.endswith("/api/sync"):
                sync_attempts.append(True)
                if len(sync_attempts) == 1:
                    route.fulfill(json={"acknowledged":4})
                elif len(sync_attempts) == 2:
                    route.fulfill(json={"acknowledged":2,"omitted":1})
                elif len(sync_attempts) == 3:
                    route.fulfill(status=422,json={"error":"本轮全部拒收"})
                else:
                    route.fulfill(json={"acknowledged":0})
            elif route.request.url.endswith("/api/local"):
                values = {name:100 for name in "ABCDEFGH"}
                values["ZCode"] = 1_000_000
                route.fulfill(json={"today":{"total_tokens":0}, "week":{"total_tokens":1_000_800,
                    "tools":values,"models":values},"experimental":{"enabled":False,"sources":{},"scan_paths":{}},
                    "cursor":{"imported":False}, "sync":{"mode":"login","connected":True,"pending":4,"records":{"Codex":15,"Claude Code":22}}, "privacy":"demo"})
            else:
                route.fulfill(json={})
        page.route("http://windows.test/**", respond)
        page.goto("http://windows.test/index.html", wait_until="networkidle")
        for kind in ("tools","models"):
            bars = page.locator("#" + kind + " .bar")
            assert bars.count() == 9 and "ZCode" in bars.first.inner_text()
            assert bars.first.locator("progress").evaluate("(p) => p.position") == 1
        assert "登录启动" in page.locator("#sync-error").inner_text()
        assert "4 条" in page.locator("#pending").inner_text()
        assert "可升级到" in page.locator("#version").inner_text()
        page.set_viewport_size({"width":1180,"height":900})
        page.locator("#personal").click()
        page.locator("#personal-content table").first.wait_for()
        text = page.locator("#personal-content").inner_text()
        assert "Windows 1（本机）" in text and "Mac 1" in text and "43.5%" in text and "100%" in text
        page.locator("#personal-content").screenshot(path=str(artifacts / "personal.png"))
        page.locator("#sync-now").click()
        page.get_by_text("已确认 4 条日汇总",exact=True).wait_for()
        assert page.locator("#personal-content").inner_text() == ""
        for expected in ["已确认 2 条日汇总，跳过 1 条", "本轮全部拒收", "本轮没有可上传的日汇总"]:
            page.locator("#sync-now").click()
            page.get_by_text(expected, exact=True).wait_for()
        assert not errors, errors
        print("Annual report, viewer boundary, mobile layout and PNG verified")
    finally:
        context.close()

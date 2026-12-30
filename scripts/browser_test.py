"""Optional local smoke test. Requires Windows, installed browsers, Python and Playwright."""
from ctypes import POINTER, WinDLL, byref, c_uint, c_void_p
from argparse import ArgumentParser
from ctypes.wintypes import HWND, LPCWSTR, LPARAM, WPARAM, UINT, BOOL, RECT, POINT
from pathlib import Path
import subprocess
import tempfile
import time

from playwright.sync_api import sync_playwright

user32 = WinDLL("user32")
user32.FindWindowW.argtypes = [LPCWSTR, LPCWSTR]
user32.FindWindowW.restype = HWND
user32.IsWindowVisible.argtypes = [HWND]
user32.IsWindowVisible.restype = BOOL
user32.PostMessageW.argtypes = [HWND, UINT, WPARAM, LPARAM]
user32.GetDpiForWindow.argtypes = [HWND]
user32.SetThreadDpiAwarenessContext.argtypes = [c_void_p]
user32.SetThreadDpiAwarenessContext.restype = c_void_p
user32.SetThreadDpiAwarenessContext(-4)
user32.GetWindowRect.argtypes = [HWND, POINTER(RECT)]
user32.GetDlgItem.argtypes = [HWND, c_uint]
user32.GetDlgItem.restype = HWND
user32.WindowFromPoint.argtypes = [POINT]
user32.WindowFromPoint.restype = HWND
user32.GetForegroundWindow.restype = HWND
user32.GetWindowThreadProcessId.argtypes = [HWND, POINTER(c_uint)]


def find_panel():
    return user32.FindWindowW("JustNow.Sidecar.v1", "JustNow")


def wait(check, desc, timeout=6):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(0.04)
    raise RuntimeError(desc)


def pid(hwnd):
    result = c_uint()
    user32.GetWindowThreadProcessId(hwnd, byref(result))
    return result.value


def bounds(hwnd):
    r = RECT()
    assert user32.GetWindowRect(hwnd, byref(r))
    return r


def post_click(hwnd, x, y):
    point = (round(y) << 16) + round(x)
    assert user32.PostMessageW(hwnd, 0x201, 1, point)
    assert user32.PostMessageW(hwnd, 0x202, 0, point)


def run(browser, panel, app, file):
    context = browser.new_context(offline=True, accept_downloads=False)
    page = context.new_page()
    page.set_content('<title>JustNow local test</title><input type="file" accept=".txt">')
    page.bring_to_front()
    page.locator("input").click(timeout=4000)
    wait(lambda: user32.IsWindowVisible(panel), 'Native file dialog did not show the panel')
    time.sleep(0.35)
    assert pid(panel) == app.pid
    # Both the panel and the foreground dialog must belong to the test fixture.
    browser_pid = browser.new_browser_cdp_session().send("SystemInfo.getProcessInfo")
    owners = [proc["id"] for proc in browser_pid["processInfo"]]
    original = user32.GetForegroundWindow()
    assert pid(original) in owners
    scale = user32.GetDpiForWindow(panel) / 96
    post_click(panel, 306 * scale, 25 * scale)
    wait(lambda: user32.IsWindowVisible(panel) and
         bounds(panel).bottom - bounds(panel).top < 50 * scale, "No restore button")
    assert user32.GetForegroundWindow() == original
    button = bounds(panel)
    native = bounds(user32.GetDlgItem(original, 1))
    assert button.right < native.left
    assert abs(button.top + button.bottom - native.top - native.bottom) <= 2
    x = (button.left + button.right) // 2
    y = (button.top + button.bottom) // 2
    assert user32.WindowFromPoint(POINT(x, y)) == panel
    post_click(panel, x - button.left, y - button.top)
    wait(lambda: user32.IsWindowVisible(panel) and
         bounds(panel).bottom - bounds(panel).top > 180 * scale, "Did not expand")
    assert user32.GetForegroundWindow() == original
    time.sleep(0.3)
    post_click(panel, 100 * scale, 163 * scale)
    wait(lambda: not user32.IsWindowVisible(panel), "Panel didn't close")
    page.wait_for_function("document.querySelector('input').files.length === 1", timeout=4000)
    selected = page.locator("input").evaluate("(el) => el.files[0].name")
    assert selected == file.name
    context.close()


if __name__ == "__main__":
    parser = ArgumentParser()
    parser.add_argument("--exe", type=Path, default=Path(__file__).resolve().parents[1] / "dist" / "JustNow.exe")
    exe = parser.parse_args().exe.resolve(strict=True)
    if find_panel():
        raise SystemExit("Exit JustNow before running tests.")
    with tempfile.TemporaryDirectory(prefix="JustNowBrowser-") as tmp, sync_playwright() as pw:
        sample = Path(tmp) / "中文 文件 01.txt"
        sample.write_text("local test")
        app = subprocess.Popen([str(exe), "--folder", tmp])
        try:
            wait(find_panel, "JustNow did not start")
            pane = find_panel()
            for channel in ("chrome", "msedge"):
                browser = pw.chromium.launch(channel=channel, headless=False, args=["--no-first-run"])
                try:
                    run(browser, pane, app, sample)
                    print(f"PASS {channel} {browser.version}, collapse, reopen, native file selection", flush=True)
                finally:
                    browser.close()
        finally:
            if find_panel() and pid(find_panel()) == app.pid:
                user32.PostMessageW(find_panel(), 0x10, 0, 0)
            try:
                app.wait(timeout=3)
            except subprocess.TimeoutExpired:
                app.terminate()
                app.wait()


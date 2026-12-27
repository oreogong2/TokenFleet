const repo = "https://github.com/oreogong2/TokenFleet.git";

export function sourceCommand(release, origin, windows) {
  if (!/^https:\/\/[a-z0-9]+(?:[.-][a-z0-9]+)+$/.test(origin)
      || !/^0\.\d+\.\d+-beta\.\d+$/.test(release?.version)
      || !/^[0-9a-f]{40}$/.test(release?.commit)) throw new Error("invalid release");
  const {version, commit} = release;
  const folder = "TokenFleet-" + version;
  const clone = "git clone --no-checkout --single-branch --no-tags --branch v" + version + " " + repo + " " + folder;
  const tag = "refs/tags/v" + version + "^{commit}";
  const checkout = 'git -C ' + folder + ' checkout --detach "' + tag + '"';
  const verify = "git -C " + folder + " rev-parse HEAD";
  const status = "git -C " + folder + " status --porcelain";
  if (windows) {
    return [
      "& {", clone, 'if ($LASTEXITCODE -ne 0) { throw "Clone failed" }',
      checkout, 'if ($LASTEXITCODE -ne 0) { throw "Checkout failed" }',
      'if ((' + verify + ') -cne "' + commit + '") { throw "Unexpected revision" }',
      '$changes = ' + status, 'if ($LASTEXITCODE -ne 0 -or $changes) { throw "Unverified source" }',
      '$identity = Get-Content -ErrorAction Stop -Raw -Encoding ASCII .\\' + folder + '\\config\\release_identity.json | ConvertFrom-Json -ErrorAction Stop',
      'if ($identity.release_version -cne "' + version + '") { throw "Unexpected version" }',
      'powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\\' + folder +
          '\\clients\\windows\\install.ps1 -CommunityServer ' + origin, 'if ($LASTEXITCODE -ne 0) { throw "Installation failed" }', "}",
    ].join("\n");
  }
  return [clone,checkout,'test "$(' + verify + ')" = "' + commit + '"',
      'changes="$(' + status + ')"', 'test -z "$changes"',
      'test "$(/usr/bin/plutil -extract release_version raw -o - ' + folder + '/config/release_identity.json)" = "' + version + '"',
      'bash ' + folder + '/script/install_from_source.sh --enable-community-sync --community-server ' + origin
    ].join(" && \\\n  ");
}

export async function setupInstall(panel, origin, signal) {
  try {
    const response = await fetch("/desktop-release.json", {cache:"no-store",credentials:"omit",redirect:"error",signal});
    if (!response.ok) return;
    const release = await response.json();
    const mac = sourceCommand(release, origin, false);
    const windows = sourceCommand(release, origin, true);
    if (signal.aborted) return;
    const code = panel.querySelector("pre");
    const hint = panel.querySelector("[data-requirements]");
    const copy = panel.querySelector("[data-copy]");
    panel.querySelector("a").href = "https://github.com/oreogong2/TokenFleet/releases/tag/v" + release.version;
    panel.querySelector("[data-version]").textContent = release.version + " · " + release.commit;
    const choose = target => {
      const win = target.dataset.platform === "windows";
      code.textContent = win ? windows : mac;
      hint.textContent = win ? "Windows 10/11 · 先装好 Git 和 Python 3.10 以上版本，在 PowerShell 运行。" :
        "macOS 14 及以上 · 先装好 Xcode 命令行工具，在终端运行。";
      for (const b of panel.querySelectorAll("[data-platform]")) b.setAttribute("aria-pressed",String(b === target));
      copy.textContent = "复制安装命令";
    };
    choose(panel.querySelector("[data-platform]"));
    for (const button of panel.querySelectorAll("[data-platform]")) {
      button.addEventListener("click", () => choose(button), {signal});
    }
    copy.addEventListener("click", async () => {
      try { await navigator.clipboard.writeText(code.textContent); copy.textContent = "已复制"; }
      catch { panel.querySelector("details").open = true; copy.textContent = "请手动选择下方命令"; }
    },{signal});
    panel.hidden = false;
  } catch { /* Keep the regular installation guide if no reviewed release is available. */ }
}

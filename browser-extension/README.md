# Haulen browser extensions

[简体中文](#简体中文)

The extension adds three commands to the right-click menu: **Download with Haulen**, **Download selected links** and **Download all links on this page**. The toolbar button does the last one. The links go to Haulen as `haulen://add?url=…`, and Haulen shows them before it downloads.

These are early versions that you load yourself. They are not in the extension stores.

| Browser | Steps |
|---|---|
| Chrome, Edge, Arc, Opera | Open `chrome://extensions`, turn on **Developer mode**, choose **Load unpacked** and pick the `chromium` folder |
| Firefox 121 or later | Open `about:debugging#/runtime/this-firefox`, choose **Load Temporary Add-on** and pick `chromium/manifest.json`. Firefox removes it when it quits |
| Safari | Run `browser-extension/safari/make-project.sh` (needs Xcode), open the project in `build/safari-extension`, run it, then turn the extension on in Safari → Settings → Extensions. You may first have to choose **Allow unsigned extensions** in the Developer settings |

**Permissions.** `contextMenus` for the menu, `activeTab` and `scripting` to read the links of the page you click on, at the moment you click. The extension has no access to other pages, your history or your cookies. That is also why a download that needs you to be signed in can fail in Haulen.

## 简体中文

扩展会在右键菜单中加入三个命令：「使用 Haulen 下载」「下载选中链接」「下载页面全部链接」，点击工具栏按钮等同于最后一个。链接以 `haulen://add?url=…` 发送给 Haulen，Haulen 会先显示，再下载。

目前是早期版本，需要自行加载，尚未上架扩展商店。

| 浏览器 | 步骤 |
|---|---|
| Chrome、Edge、Arc、Opera | 打开 `chrome://extensions`，开启「开发者模式」，点「加载已解压的扩展程序」，选择 `chromium` 文件夹 |
| Firefox 121 或更高版本 | 打开 `about:debugging#/runtime/this-firefox`，点「临时载入附加组件」，选择 `chromium/manifest.json`。退出 Firefox 后会被移除 |
| Safari | 运行 `browser-extension/safari/make-project.sh`（需要 Xcode），打开 `build/safari-extension` 中的工程并运行，然后在 Safari → 设置 → 扩展中启用。可能需要先在「开发者」设置中勾选「允许未签名的扩展」 |

**权限。** `contextMenus` 用于菜单；`activeTab` 和 `scripting` 只在你点击时读取当前页面的链接。扩展无法访问其他页面、浏览记录或 Cookie。因此，需要登录的下载在 Haulen 中可能会失败。

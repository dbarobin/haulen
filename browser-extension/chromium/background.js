// Sends links to Haulen as haulen://add?url=…&url=…
// Haulen shows them and asks before it downloads. Nothing is stored, and nothing goes anywhere else.
const MAXIMUM = 500; // As in HaulenURL.maximumLinks.
const SCHEMES = new Set(["http:", "https:", "ftp:", "magnet:"]);

function address(links) {
  const usable = [...new Set(links)].filter((link) => URL.canParse(link) && SCHEMES.has(new URL(link).protocol));
  if (!usable.length) return null;
  return "haulen://add?" + usable.slice(0, MAXIMUM).map((link) => "url=" + encodeURIComponent(link)).join("&");
}

// These run inside the page, so they cannot use anything from this file.
function linksInSelection() {
  const selection = getSelection();
  const links = [...document.links].filter((link) => selection.containsNode(link, true)).map((link) => link.href);
  // Addresses written as plain text count too.
  return links.concat(selection.toString().match(/(?:https?:\/\/|ftp:\/\/|magnet:\?)[^\s<>"']+/g) ?? []);
}
function linksInPage() {
  return [...document.links].map((link) => link.href);
}
function openInPage(target) {
  location.href = target;
}

async function send(tab, links) {
  const target = address(links);
  if (!target || !tab?.id) return;
  // Safari opens another app only from the page itself.
  if (location.protocol === "safari-web-extension:") {
    await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: openInPage, args: [target] });
  } else {
    await chrome.tabs.update(tab.id, { url: target });
  }
}

async function collect(tab, frameId, func) {
  const target = frameId ? { tabId: tab.id, frameIds: [frameId] } : { tabId: tab.id };
  const results = await chrome.scripting.executeScript({ target, func });
  return results.flatMap((result) => result.result ?? []);
}

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.removeAll(() => {
    const add = (id, contexts) => chrome.contextMenus.create({ id, title: chrome.i18n.getMessage(id), contexts });
    add("link", ["link", "video", "audio", "image"]);
    add("selection", ["selection"]);
    add("page", ["page"]);
  });
});

// Pages of the browser itself cannot be read. There is nothing to send from them.
const quietly = (work) => work.catch((error) => console.info("Haulen:", error.message));

chrome.contextMenus.onClicked.addListener((info, tab) => quietly((async () => {
  if (info.menuItemId === "link") return send(tab, [info.linkUrl ?? info.srcUrl]);
  return send(tab, await collect(tab, info.frameId, info.menuItemId === "selection" ? linksInSelection : linksInPage));
})()));

chrome.action.onClicked.addListener((tab) => quietly(collect(tab, 0, linksInPage).then((links) => send(tab, links))));

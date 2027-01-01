// intent.ts — hidden page bridge for the iOS Shortcuts "解析视频链接" App Intent.
// Loaded inside an offscreen WKWebView by MoriAppIntents.swift; no UI is rendered.
import { detectPlatform } from "./utils/platform.ts";
import { firstHttpUrl } from "./utils/shareLink.ts";
import {
  scrapeDouyin,
  scrapeBilibili,
  scrapeRedNote,
  scrapeWeibo,
} from "./scrapers/index.ts";

const SUPPORTED = ["douyin", "bilibili", "rednote", "weibo"];

function errorMessage(err: unknown) {
  if (err instanceof Error && err.message) return err.message;
  return String(err || "解析失败");
}

function normalizeDownload(item: any) {
  if (!item || typeof item !== "object") return null;
  const url = typeof item.url === "string" ? item.url : "";
  if (!url) return null;
  const out: Record<string, any> = { url };
  if (item.type) out.type = String(item.type);
  if (item.quality) out.quality = String(item.quality);
  if (item.label) out.label = String(item.label);
  if (item.format) out.format = String(item.format);
  if (item.size) out.size = item.size;
  if (item.headers && typeof item.headers === "object") out.headers = item.headers;
  return out;
}

async function buildResult(rawText: string): Promise<string> {
  let platform = "unknown";
  try {
    const text = String(rawText || "").trim();
    const url = firstHttpUrl(text) || (/^https?:\/\//i.test(text) ? text : "");
    if (!url) {
      return JSON.stringify({ status: false, platform, message: "没有找到有效的 http(s) 链接" });
    }
    platform = detectPlatform(url);
    if (!SUPPORTED.includes(platform)) {
      return JSON.stringify({
        status: false,
        platform,
        message: "快捷指令暂只支持抖音、B站、小红书、微博",
      });
    }

    let data: any = null;
    if (platform === "douyin") data = await scrapeDouyin(url);
    else if (platform === "bilibili") data = await scrapeBilibili(url);
    else if (platform === "rednote") data = await scrapeRedNote(url);
    else if (platform === "weibo") data = await scrapeWeibo(url);

    if (!data || data.status === false) {
      return JSON.stringify({
        status: false,
        platform,
        message: (data && data.message) || "解析失败：平台未返回结果",
      });
    }

    const result = data.result || data.data || data;
    const downloads: any[] = [];
    const source = Array.isArray(result?.downloads) ? result.downloads : [];
    for (const item of source) {
      const normalized = normalizeDownload(item);
      if (normalized) downloads.push(normalized);
    }
    if (result?.url && downloads.length === 0) {
      const normalized = normalizeDownload({ url: result.url, type: result.type, quality: result.quality });
      if (normalized) downloads.push(normalized);
    }

    return JSON.stringify({
      status: true,
      platform,
      sourceUrl: url,
      title: result?.title || "",
      author: result?.author || "",
      thumbnail: result?.thumbnail || "",
      downloads,
    });
  } catch (err) {
    return JSON.stringify({ status: false, platform, message: errorMessage(err) });
  }
}

async function parseLink(rawText: string): Promise<string> {
  let output = "";
  try {
    output = await buildResult(rawText);
  } catch (err) {
    output = JSON.stringify({ status: false, platform: "unknown", message: errorMessage(err) });
  }
  try {
    window.MoriIntentBridge?.finish?.(output);
  } catch (_) {}
  return output;
}

window.__moriIntentParse = parseLink;
window.__moriIntentReady = true;

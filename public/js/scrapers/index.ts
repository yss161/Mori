// Mori Scraper Engine Runtime Loader
// GNU General Public License v3.0 — (C) 2026 coflyn.

import * as utils from "../utils/index.ts";
import * as urlUtils from "../utils/urlUtils.ts";

// The bundle is evaluated at runtime, so its exports are untyped here
type CoreScrapers = Record<string, (...args: any[]) => Promise<any>>;

// Mirrors ScraperRequest in src-scrapers/httpHelper.ts
export interface ScraperRequest {
  url: string;
  method?: string;
  headers?: Record<string, string>;
  data?: any;
  params?: Record<string, string>;
  responseType?: string;
  rawResponse?: boolean;
  parseJson?: boolean;
}

export interface ProgressOptions<S> {
  isCancelled?: () => boolean;
  onStatus?: S;
}

// Every scrape wrapper takes an optional server choice; single-server cores ignore it
type ScrapeArgs = [url: string, source?: string | null];

let _corePromise: Promise<CoreScrapers> | null = null;

async function fetchBundleText() {
  const urls = [
    "js/scrapers/bundle.js",
    "/js/scrapers/bundle.js",
    "./js/scrapers/bundle.js",
    "file:///android_asset/public/js/scrapers/bundle.js",
  ];
  for (const u of urls) {
    try {
      const res = await fetch(u);
      if (res.ok) return res.text();
    } catch (_) {}
  }
  // XHR fallback (Android WebView edge cases)
  if (typeof XMLHttpRequest !== "undefined") {
    for (const u of urls) {
      const text = await new Promise((resolve) => {
        const xhr = new XMLHttpRequest();
        xhr.open("GET", u, true);
        xhr.onload = () => (xhr.status === 200 || (xhr.status === 0 && xhr.responseText)) ? resolve(xhr.responseText) : resolve(null);
        xhr.onerror = () => resolve(null);
        xhr.send();
      });
      if (text) return text;
    }
  }
  throw new Error("[Mori] Could not load scrapers/bundle.js");
}

async function loadCoreScrapers() {
  if (_corePromise) return _corePromise;
  _corePromise = (async () => {
    try {
      // The bundle reads these when it runs
      window.__moriDeps = { utils, urlUtils };
      const scriptText = await fetchBundleText();
      const fn = new Function(
        scriptText +
          "\nreturn typeof __MoriCoreScrapers !== 'undefined' ? __MoriCoreScrapers : (typeof window !== 'undefined' ? window.__MoriCoreScrapers : null);"
      );
      const mod = fn();

      if (!mod) throw new Error("[Mori] Failed to instantiate core scraper modules.");

      window.__MoriCoreScrapers = mod;
      return mod;
    } catch (e) {
      console.error("[Mori] Fatal init error:", e);
      if (typeof window.showFatalErrorModal === "function") {
        window.showFatalErrorModal((e as Error).message || String(e));
      }
      throw e;
    }
  })();
  return _corePromise;
}

// HTTP for app code too, so the app and the scrapers share one client
export async function scraperFetch(...args: [options: ScraperRequest, serverName?: string]): Promise<any> { return (await loadCoreScrapers()).scraperFetch(...args); }
export async function resolveUrl(
  ...args: [url: string, opts?: ProgressOptions<(message: string, percent: number) => void>]
): Promise<string | null> { return (await loadCoreScrapers()).resolveUrl(...args); }

export async function scrapeTikTok(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeTikTok(...args); }

export async function scrapeYouTube(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeYouTube(...args); }
export async function resolveYouTubeDownload(
  ...args: [videoId: string, format?: string, quality?: string, opts?: ProgressOptions<(progress: number, total?: number) => void>]
): Promise<any> { return (await loadCoreScrapers()).resolveYouTubeDownload(...args); }

export async function scrapeInstagram(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeInstagram(...args); }

export async function scrapeTwitter(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeTwitter(...args); }

export async function scrapeSpotify(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeSpotify(...args); }

export async function scrapeBilibili(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeBilibili(...args); }
export async function scrapePixiv(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapePixiv(...args); }
export async function scrapeRedNote(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeRedNote(...args); }

function extractDouyinItemIdFromLink(rawUrl: string): string | null {
  if (!rawUrl || typeof rawUrl !== "string") return null;
  const patterns = [
    /\/(?:video|note|slides)\/(\d{15,22})/i,
    /[?&](?:modal_id|aweme_id|group_id|item_ids)=(\d{15,22})/i,
  ];
  for (const re of patterns) {
    const match = rawUrl.match(re);
    if (match?.[1]) return match[1];
  }
  return null;
}

function requestDouyinWebDetail(awemeId: string | null): Promise<any | null> {
  if (!awemeId) return Promise.resolve(null);
  const bridge = window.MoriMainBridge;
  if (!bridge?.douyinWebDetail || !window.webkit?.messageHandlers?.moriNativeBridge) {
    return Promise.resolve(null);
  }
  return new Promise((resolve) => {
    const reqId = "dyweb_" + Math.random().toString(36).substring(2, 11) + "_" + Date.now();
    const callbacks = (window.__moriNativeCallbacks = window.__moriNativeCallbacks || {});
    let finished = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const finish = (value: any | null) => {
      if (finished) return;
      finished = true;
      if (timer) clearTimeout(timer);
      delete callbacks[reqId];
      resolve(value);
    };
    timer = setTimeout(() => finish(null), 25000);
    callbacks[reqId] = (raw: string) => {
      try {
        const parsed = JSON.parse(raw);
        finish(parsed?.ok && parsed?.awemeDetail ? parsed.awemeDetail : null);
      } catch (_) {
        finish(null);
      }
    };
    try {
      bridge.douyinWebDetail(reqId, awemeId);
    } catch (_) {
      finish(null);
    }
  });
}

function douyinResolutionLabel(width: number, height: number): string {
  const shortSide = Math.min(width || 0, height || 0) || Math.max(width || 0, height || 0);
  if (shortSide >= 2160) return "4K";
  if (shortSide >= 1440) return "2K";
  if (shortSide >= 1080) return "1080P";
  if (shortSide >= 720) return "720P";
  if (shortSide >= 540) return "540P";
  if (shortSide >= 480) return "480P";
  return shortSide > 0 ? `${shortSide}P` : "原始";
}

function buildDouyinQualityDownloads(detail: any): any[] {
  const bitRateList = Array.isArray(detail?.video?.bit_rate) ? detail.video.bit_rate : [];
  const bestBySize = new Map<string, any>();

  for (const raw of bitRateList) {
    if (!raw || typeof raw !== "object") continue;
    const playAddr = raw.play_addr || {};
    const urls = Array.isArray(playAddr.url_list) ? playAddr.url_list : [];
    const url = urls.find((u: any) => typeof u === "string" && /^https?:\/\//i.test(u));
    if (!url) continue;

    const width = Number(playAddr.width) || 0;
    const height = Number(playAddr.height) || 0;
    const fps = Math.round(Number(raw.FPS) || 0);
    const bitRate = Number(raw.bit_rate) || 0;
    const dataSize = Number(playAddr.data_size) || 0;
    const isHevc = raw.is_h265 === 1 || raw.is_bytevc1 === 1 || raw.is_h265 === true || raw.is_bytevc1 === true;
    const item = {
      url,
      width,
      height,
      fps,
      bitRate,
      dataSize,
      isHevc,
      label: douyinResolutionLabel(width, height),
    };
    const key = `${width}x${height}@${fps}`;
    const prev = bestBySize.get(key);
    if (!prev || item.bitRate > prev.bitRate || (item.bitRate === prev.bitRate && item.dataSize > prev.dataSize)) {
      bestBySize.set(key, item);
    }
  }

  const sorted = Array.from(bestBySize.values()).sort(
    (a, b) => b.height - a.height || b.width - a.width || b.fps - a.fps || b.bitRate - a.bitRate,
  );
  const labelCounts = new Map<string, number>();
  for (const item of sorted) labelCounts.set(item.label, (labelCounts.get(item.label) || 0) + 1);

  return sorted.map((item) => {
    const suffix = (labelCounts.get(item.label) || 0) > 1 && item.fps ? ` ${item.fps}fps` : "";
    const qualityParts = [`${item.width}×${item.height}`];
    if (item.fps) qualityParts.push(`${item.fps}fps`);
    qualityParts.push(item.isHevc ? "HEVC" : "H.264");
    if (item.bitRate > 0) qualityParts.push(`${(item.bitRate / 1000000).toFixed(1)} Mbps`);
    return {
      type: `MP4 ${item.label}${suffix}`,
      url: item.url,
      quality: qualityParts.join(" · "),
      resolution: item.label,
      dimensions: `${item.width}×${item.height}`,
      fps: item.fps || undefined,
      codec: item.isHevc ? "HEVC" : "H.264",
      bitrateMbps: item.bitRate > 0 ? Number((item.bitRate / 1000000).toFixed(1)) : undefined,
      fileSize: item.dataSize > 0 ? item.dataSize : undefined,
      isMirror: false,
      headers: { Referer: "https://www.douyin.com/" },
    };
  });
}

function applyDouyinWebDetail(res: any, detail: any, originalUrl: string): any {
  const qualityDownloads = buildDouyinQualityDownloads(detail);
  if (qualityDownloads.length === 0) return res;

  const existingDownloads = Array.isArray(res?.result?.downloads) ? res.result.downloads : [];
  if (existingDownloads.some((dl: any) => /PHOTO|IMAGE/i.test(String(dl?.type || "")))) {
    return res;
  }

  const audioDownloads = existingDownloads.filter((dl: any) =>
    /^MP3$/i.test(String(dl?.type || "")) || /audio|music/i.test(String(dl?.type || "")),
  );
  const detailMusic = detail?.music?.play_url?.url_list?.[0];
  if (
    audioDownloads.length === 0 &&
    typeof detailMusic === "string" &&
    /^https?:\/\//i.test(detailMusic)
  ) {
    audioDownloads.push({ type: "MP3", url: detailMusic, isMirror: false });
  }

  if (res?.status && res.result) {
    res.result.downloads = [...qualityDownloads, ...audioDownloads];
    if (!res.result.thumbnail) {
      res.result.thumbnail = detail?.video?.cover?.url_list?.[0] || "";
    }
    return res;
  }

  return {
    status: true,
    result: {
      title: detail?.desc || detail?.share_info?.share_desc || "Douyin Content",
      author: detail?.author?.nickname || "Douyin User",
      thumbnail: detail?.video?.cover?.url_list?.[0] || "",
      downloads: [...qualityDownloads, ...audioDownloads],
      sourceUrl: originalUrl,
    },
  };
}

function upgradeDouyinFallbackResult(res: any): any {
  if (!res?.result?.downloads || !Array.isArray(res.result.downloads)) return res;
  res.result.downloads = res.result.downloads.map((dl: any) => {
    const type = String(dl?.type || "");
    const url = String(dl?.url || "");
    if (!/^MP4/i.test(type) || url.includes("playwm")) return dl;
    try {
      const parsed = new URL(url);
      if (!/\/aweme\/v1\/play\/?$/i.test(parsed.pathname)) return dl;
      if (!parsed.searchParams.has("ratio")) parsed.searchParams.set("ratio", "1080p");
      if (!parsed.searchParams.has("line")) parsed.searchParams.set("line", "0");
      return {
        ...dl,
        url: parsed.toString(),
        type: "MP4 1080P",
        quality: "1080×1920 · 兜底",
        resolution: "1080P",
        dimensions: "1080×1920",
        extra: "兜底",
        headers: { ...(dl.headers || {}), Referer: "https://www.douyin.com/" },
      };
    } catch (_) {
      return dl;
    }
  });
  return res;
}

export async function scrapeDouyin(url: string, ...rest: [source?: string | null]) {
  const originalUrl = url;
  let targetUrl = url;

  if (typeof url === "string" && (url.includes("v.douyin.com") || url.includes("/share/slides/"))) {
    try {
      let resolvedUrl = url;
      if (url.includes("v.douyin.com")) {
        const fetchRes = await scraperFetch(
          {
            url,
            method: "GET",
            headers: {
              "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Mobile/15E148 Safari/604.1",
              Accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            },
            rawResponse: true,
          },
          "Douyin Resolver"
        );
        if (fetchRes?.url) resolvedUrl = fetchRes.url;
      }
      const slidesMatch = resolvedUrl.match(new RegExp("share/slides/([0-9]{15,22})", "i"));
      if (slidesMatch?.[1]) {
        targetUrl = "https://www.iesdouyin.com/share/video/" + slidesMatch[1] + "/";
      } else if (resolvedUrl && resolvedUrl !== url) {
        targetUrl = resolvedUrl;
      }
    } catch (e) {
      console.warn("[Mori] Douyin resolver warning:", e);
    }
  }

  const itemId = extractDouyinItemIdFromLink(targetUrl) || extractDouyinItemIdFromLink(originalUrl);
  const webDetailPromise = requestDouyinWebDetail(itemId);

  const c = await loadCoreScrapers();
  let res;
  try {
    res = await c.scrapeDouyin(targetUrl, ...rest);
    if (!res || !res.status) {
      await new Promise((r) => setTimeout(r, 400));
      res = await c.scrapeDouyin(targetUrl, ...rest);
    }
  } catch (err) {
    await new Promise((r) => setTimeout(r, 400));
    res = await c.scrapeDouyin(targetUrl, ...rest);
  }

  const webDetail = await webDetailPromise;
  if (webDetail) {
    res = applyDouyinWebDetail(res, webDetail, originalUrl);
  }
  res = upgradeDouyinFallbackResult(res);

  if (res) {
    if (res.result) res.result.sourceUrl = originalUrl;
    if (res.data) res.data.sourceUrl = originalUrl;
    res.sourceUrl = originalUrl;
  }
  return res;
}

export async function scrapeThreads(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeThreads(...args); }
export async function scrapePinterest(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapePinterest(...args); }
export async function scrapeAppleMusic(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeAppleMusic(...args); }
export async function scrapeFacebook(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeFacebook(...args); }
export async function resolveSnapSaveRender(
  ...args: [renderPath: string, opts?: ProgressOptions<(progress: number, total?: number) => void>]
): Promise<any> { return (await loadCoreScrapers()).resolveSnapSaveRender(...args); }
export async function scrapeBandcamp(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeBandcamp(...args); }
export async function scrapeReddit(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeReddit(...args); }
export async function scrapeTeraBox(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeTeraBox(...args); }
export async function scrapeSoundCloud(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeSoundCloud(...args); }
export async function scrapeWeibo(...args: ScrapeArgs): Promise<any> { return (await loadCoreScrapers()).scrapeWeibo(...args); }

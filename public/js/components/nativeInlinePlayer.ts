import { currentLang, translations } from "../i18n/index.ts";
import type { PlayerSource } from "./player.ts";
import {
  buildPreviewBadgeText,
  getQualityShortLabel,
  parseMediaQualityMeta,
  type QualityMetaSource,
} from "../ui/mediaMeta.ts";

export type NativeInlinePlayerSource = PlayerSource & QualityMetaSource;

type InlineFrame = {
  x: number;
  y: number;
  width: number;
  height: number;
  viewportWidth: number;
  viewportHeight: number;
  radius: number;
  visible: boolean;
};

type NativeInlinePlayerHandle = {
  owner: number;
  stop: () => void;
};

let inlinePlayerSeq = 0;
let activeNativePlayer: NativeInlinePlayerHandle | null = null;

function isIosNative() {
  const cap = window.Capacitor as
    | {
        isNativePlatform?: () => boolean;
        getPlatform?: () => string;
      }
    | undefined;
  return Boolean(cap?.isNativePlatform?.() && cap?.getPlatform?.() === "ios");
}

export function isNativeInlineVideoSource(dl: NativeInlinePlayerSource) {
  if (!isIosNative()) return false;
  const rawUrl =
    typeof dl.url === "string"
      ? dl.url
      : (dl.url as { url?: string; src?: string } | undefined)?.url ||
        (dl.url as { url?: string; src?: string } | undefined)?.src ||
        "";
  if (!/^https?:\/\//i.test(rawUrl)) return false;
  if (/douyin|snssdk|douyinvod/i.test(rawUrl)) return true;
  return /douyin\.com/i.test(dl.headers?.Referer || "");
}

function previewWord() {
  return currentLang === "zh" ? "预览" : "Preview";
}

function getDownloadLabel() {
  return (
    translations[currentLang]?.["label-download"] ||
    (currentLang === "zh" ? "下载" : "Download")
  );
}

function getRetryLabel() {
  return (
    translations[currentLang]?.["status-retry"] ||
    (currentLang === "zh" ? "重试" : "Retry")
  );
}

function getErrorLabel() {
  return currentLang === "zh"
    ? "预览加载失败，请重试或切换清晰度"
    : "Preview failed to load. Retry or switch quality.";
}

function getConnectingLabel() {
  return currentLang === "zh" ? "点击播放" : "Tap to play";
}

function playIconSvg() {
  return `<svg viewBox="0 0 24 24" width="28" height="28" fill="currentColor" aria-hidden="true"><path d="M8 5v14l11-7z"/></svg>`;
}

export function createNativeInlinePlayer(
  dl: NativeInlinePlayerSource,
  resultThumbnail?: string | null,
  fallbackItems: NativeInlinePlayerSource[] = [],
) {
  const container = document.createElement("div") as HTMLDivElement & {
    _tryAutoPlay?: () => void;
    _cleanup?: () => void;
    _pause?: () => void;
  };
  container.className = "mori-player-container mori-native-player-container";
  container.style.backgroundColor = "#000";

  const allSources: NativeInlinePlayerSource[] = [dl];
  for (const item of fallbackItems) {
    if (!item || !isNativeInlineVideoSource(item)) continue;
    if (allSources.some((existing) => existing.url === item.url)) continue;
    allSources.push(item);
  }

  const primaryMeta = parseMediaQualityMeta(dl);
  if (primaryMeta.dimensions) {
    const match = primaryMeta.dimensions.match(/^(\d{2,4})×(\d{2,4})$/);
    if (match) {
      container.style.aspectRatio = `${match[1]} / ${match[2]}`;
    }
  }

  const posterSrc = dl.thumbnail || resultThumbnail || "";
  if (posterSrc) {
    const poster = document.createElement("img");
    poster.className = "mori-native-poster";
    poster.src = posterSrc;
    poster.referrerPolicy = "no-referrer";
    poster.alt = "";
    poster.addEventListener("error", () => {
      poster.style.display = "none";
    });
    container.appendChild(poster);
  }

  const badge = document.createElement("div");
  badge.className = "mori-preview-badge";
  container.appendChild(badge);

  const playBtn = document.createElement("button");
  playBtn.type = "button";
  playBtn.className = "mori-native-play-btn";
  playBtn.setAttribute("aria-label", getConnectingLabel());
  playBtn.innerHTML = playIconSvg();
  container.appendChild(playBtn);

  const status = document.createElement("div");
  status.className = "mori-native-status hidden";
  container.appendChild(status);

  const owner = ++inlinePlayerSeq;
  let currentIndex = 0;
  let sessionId = "";
  let started = false;
  let destroyed = false;
  let everVisible = false;
  let frameRaf: number | null = null;
  let resizeObserver: ResizeObserver | null = null;
  let activeHandle: NativeInlinePlayerHandle | null = null;

  const setBadgeFor = (index: number) => {
    const source = allSources[index] || allSources[0];
    badge.textContent = buildPreviewBadgeText(source, previewWord());
  };
  setBadgeFor(0);

  const setLoading = (loading: boolean) => {
    container.classList.toggle("mori-native-loading", loading);
    container.classList.toggle("mori-loading", loading);
  };

  const hideStatus = () => {
    status.classList.add("hidden");
    status.replaceChildren();
  };

  const readFrame = (): InlineFrame => {
    const rect = container.getBoundingClientRect();
    const viewportWidth =
      window.innerWidth || document.documentElement.clientWidth || 0;
    const viewportHeight =
      window.innerHeight || document.documentElement.clientHeight || 0;
    const styles = getComputedStyle(container);
    const radius = parseFloat(styles.borderTopLeftRadius || "0") || 0;
    const rectVisible =
      rect.width > 1 &&
      rect.height > 1 &&
      rect.bottom > 0 &&
      rect.top < viewportHeight &&
      rect.right > 0 &&
      rect.left < viewportWidth;
    if (rectVisible) everVisible = true;
    const visible = everVisible ? rectVisible : true;
    return {
      x: rect.left,
      y: rect.top,
      width: rect.width,
      height: rect.height,
      viewportWidth,
      viewportHeight,
      radius,
      visible,
    };
  };

  const sendFrame = () => {
    if (destroyed || !started || !sessionId) return;
    const frame = readFrame();
    try {
      window.MoriMainBridge?.inlineFrame?.({
        id: sessionId,
        ...frame,
      });
    } catch (_) {}
  };

  const scheduleFrame = () => {
    if (destroyed || frameRaf !== null) return;
    frameRaf = requestAnimationFrame(() => {
      frameRaf = null;
      sendFrame();
    });
  };

  const showError = (message: string) => {
    started = false;
    setLoading(false);
    playBtn.classList.add("hidden");
    status.replaceChildren();

    const text = document.createElement("div");
    text.className = "mori-native-error-text";
    text.textContent = message || getErrorLabel();
    status.appendChild(text);

    const actions = document.createElement("div");
    actions.className = "mori-native-error-actions";

    const addAction = (label: string, index: number, primary = false) => {
      const btn = document.createElement("button");
      btn.type = "button";
      if (primary) btn.classList.add("primary");
      btn.textContent = label;
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        startPlayback(index, true);
      });
      actions.appendChild(btn);
    };

    addAction(getRetryLabel(), currentIndex, true);

    const fallbackIndices: number[] = [];
    const orderedFallbackIndices = [
      ...allSources.map((_, index) => index).slice(currentIndex + 1),
      ...allSources.map((_, index) => index).slice(0, currentIndex),
    ];
    for (const index of orderedFallbackIndices) {
      const candidateLabel = getQualityShortLabel(allSources[index]);
      if (!candidateLabel) continue;
      fallbackIndices.push(index);
      if (fallbackIndices.length >= 2) break;
    }
    for (const index of fallbackIndices) {
      const label = getQualityShortLabel(allSources[index]);
      if (!label) continue;
      addAction(
        currentLang === "zh" ? `用 ${label} 重试` : `Retry ${label}`,
        index,
      );
    }

    status.appendChild(actions);
    status.classList.remove("hidden");
  };

  const stopActiveHandle = () => {
    try {
      activeHandle?.stop();
    } catch (_) {}
    if (activeHandle) {
      if (activeNativePlayer === activeHandle) {
        activeNativePlayer = null;
      }
      activeHandle = null;
    }
  };

  const stopPlayback = (preserveError = false) => {
    const previousSession = sessionId;
    sessionId = "";
    started = false;
    stopActiveHandle();
    if (previousSession) {
      try {
        window.MoriMainBridge?.inlineStop?.(previousSession);
      } catch (_) {}
    }
    setLoading(false);
    if (!preserveError) {
      hideStatus();
      playBtn.classList.remove("hidden");
    }
    setBadgeFor(currentIndex);
  };

  const onNativeEvent = (event: Event) => {
    if (destroyed) return;
    const detail = ((event as CustomEvent).detail || {}) as {
      id?: string;
      event?: string;
      message?: string;
    };
    if (!detail.id || detail.id !== sessionId) return;
    if (detail.event === "error") {
      showError(detail.message || getErrorLabel());
    }
  };

  const startPlayback = (index = currentIndex, autoplay = true) => {
    if (destroyed) return;
    if (!isNativeInlineVideoSource(allSources[index] || allSources[0])) {
      showError(getErrorLabel());
      return;
    }
    const source = allSources[index] || allSources[0];
    currentIndex = index;
    stopActiveHandle();
    if (activeNativePlayer && activeNativePlayer.owner !== owner) {
      try {
        activeNativePlayer.stop();
      } catch (_) {}
      activeNativePlayer = null;
    }
    hideStatus();
    playBtn.classList.add("hidden");
    setBadgeFor(currentIndex);
    setLoading(true);
    badge.textContent = buildPreviewBadgeText(source, previewWord());

    const id = `inline_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
    sessionId = id;
    started = true;
    const frame = readFrame();

    const headers: Record<string, string> = {
      Referer: "https://www.douyin.com/",
      "User-Agent":
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
      ...(source.headers || {}),
    };
    const loop = localStorage.getItem("mori_loop") !== "false";
    const config = {
      id,
      url: source.url,
      headers,
      badgeText: buildPreviewBadgeText(source, previewWord()),
      loop,
      autoplay,
      ...frame,
    };

    try {
      const bridge = window.MoriMainBridge;
      if (!bridge?.inlinePlay) {
        throw new Error("inline player bridge unavailable");
      }
      bridge.inlinePlay(config);
      activeHandle = {
        owner,
        stop: () => {
          try {
            bridge.inlineStop?.(id);
          } catch (_) {}
        },
      };
      activeNativePlayer = activeHandle;
      scheduleFrame();
    } catch (err) {
      console.error("Native inline player failed to start:", err);
      showError(getErrorLabel());
    }
  };

  playBtn.addEventListener("click", (e) => {
    e.preventDefault();
    e.stopPropagation();
    startPlayback(currentIndex, true);
  });

  window.addEventListener("mori_inline_player_event", onNativeEvent);
  window.addEventListener("scroll", scheduleFrame, {
    passive: true,
    capture: true,
  });
  window.addEventListener("resize", scheduleFrame, { passive: true });
  if (window.visualViewport) {
    window.visualViewport.addEventListener("scroll", scheduleFrame, {
      passive: true,
    });
    window.visualViewport.addEventListener("resize", scheduleFrame, {
      passive: true,
    });
  }
  if (typeof ResizeObserver !== "undefined") {
    resizeObserver = new ResizeObserver(scheduleFrame);
    resizeObserver.observe(container);
  }

  container._tryAutoPlay = () => {
    if (destroyed || started) return;
    if (localStorage.getItem("mori_autoplay") === "false") return;
    startPlayback(currentIndex, true);
  };

  container._pause = () => {
    if (!sessionId) return;
    try {
      window.MoriMainBridge?.inlinePause?.(sessionId);
    } catch (_) {}
  };

  container._cleanup = () => {
    if (destroyed) return;
    destroyed = true;
    if (activeHandle && activeNativePlayer?.owner === owner) {
      activeNativePlayer = null;
    }
    stopPlayback(true);
    window.removeEventListener("mori_inline_player_event", onNativeEvent);
    window.removeEventListener("scroll", scheduleFrame, true);
    window.removeEventListener("resize", scheduleFrame);
    if (window.visualViewport) {
      window.visualViewport.removeEventListener("scroll", scheduleFrame);
      window.visualViewport.removeEventListener("resize", scheduleFrame);
    }
    if (frameRaf !== null) {
      cancelAnimationFrame(frameRaf);
      frameRaf = null;
    }
    resizeObserver?.disconnect();
    resizeObserver = null;
  };

  return container;
}

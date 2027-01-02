import { formatBytes } from "../downloader/size.ts";

export type QualityMetaSource = {
  type?: string;
  quality?: string;
  resolution?: string;
  dimensions?: string;
  fps?: number;
  codec?: string;
  bitrateMbps?: number;
  fileSize?: number;
  extra?: string;
};

export type MediaQualityMeta = {
  format: string;
  resolution?: string;
  dimensions?: string;
  fps?: string;
  codec?: string;
  bitrate?: string;
  size?: string;
  extras: string[];
};

function normalizeResolution(raw: string) {
  return raw.trim().toUpperCase();
}

function resolutionFromDimensions(dimensions?: string) {
  if (!dimensions) return "";
  const match = dimensions.match(/(\d{2,4})\s*[×xX*]\s*(\d{2,4})/);
  if (!match) return "";
  const shortSide = Math.min(Number(match[1]) || 0, Number(match[2]) || 0);
  if (shortSide >= 2160) return "4K";
  if (shortSide >= 1440) return "2K";
  if (shortSide >= 1080) return "1080P";
  if (shortSide >= 720) return "720P";
  if (shortSide >= 540) return "540P";
  if (shortSide >= 480) return "480P";
  if (shortSide >= 360) return "360P";
  return "";
}

function normalizeCodec(raw: string) {
  const compact = raw.replace(/\s+/g, "").toUpperCase();
  if (compact === "H.265" || compact === "H265" || compact === "HEVC") return "HEVC";
  if (compact === "H.264" || compact === "H264") return "H.264";
  return compact;
}

export function parseMediaQualityMeta(dl: QualityMetaSource): MediaQualityMeta {
  const cleanType = (dl.type || "")
    .replace(/\s*\[(MP3|MP4|JPG|PNG|WEBP|MOV|WEBM|M4A)\]/gi, "")
    .trim();
  const formatMatch = cleanType.match(
    /^(MP4|MP3|M4A|WEBM|MOV|MKV|JPG|JPEG|PNG|WEBP|GIF|PDF|IMAGE|PHOTO|VIDEO)\b/i,
  );
  const format = (formatMatch?.[1] || "").toUpperCase();

  let resolution = dl.resolution ? normalizeResolution(dl.resolution) : "";
  let dimensions = dl.dimensions ? dl.dimensions.trim() : "";
  let fps = dl.fps && dl.fps > 0 ? `${dl.fps}FPS` : "";
  let codec = dl.codec ? normalizeCodec(dl.codec) : "";
  let bitrate =
    typeof dl.bitrateMbps === "number" && dl.bitrateMbps > 0
      ? `${dl.bitrateMbps} MBPS`
      : "";
  let size = dl.fileSize && dl.fileSize > 0 ? formatBytes(dl.fileSize) : "";
  const extras: string[] = [];
  const addExtra = (value?: string) => {
    const text = (value || "").trim();
    if (!text) return;
    if (!extras.some((item) => item.toLowerCase() === text.toLowerCase())) {
      extras.push(text);
    }
  };

  if (dl.extra) addExtra(dl.extra);

  const typeResolution = cleanType.match(
    /\b(8K|4K|2K|2160P|1440P|1080P|720P|540P|480P|360P|\d{3,4}P)\b/i,
  );
  if (!resolution && typeResolution) resolution = normalizeResolution(typeResolution[1]);
  if (!fps) {
    const fpsTypeMatch = cleanType.match(/(\d+)\s*fps/i);
    if (fpsTypeMatch) fps = `${fpsTypeMatch[1]}FPS`;
  }

  const quality = (dl.quality || "").trim();
  if (quality) {
    const parts = quality
      .split(/\s*[·|•]\s*|\s{2,}/)
      .map((part) => part.trim())
      .filter(Boolean);
    for (const part of parts) {
      if (!dimensions) {
        const dimMatch = part.match(/^(\d{2,4})\s*[×xX*]\s*(\d{2,4})$/);
        if (dimMatch) {
          dimensions = `${dimMatch[1]}×${dimMatch[2]}`;
          continue;
        }
      }
      if (!fps && /(\d+)\s*(?:fps|帧)/i.test(part)) {
        const match = part.match(/(\d+)\s*(?:fps|帧)/i);
        if (match) {
          fps = `${match[1]}FPS`;
          continue;
        }
      }
      if (!codec && /^(HEVC|H\.?265|H\.?264|AV1|VP9|MPEG-?4)$/i.test(part.replace(/\s+/g, ""))) {
        codec = normalizeCodec(part);
        continue;
      }
      if (!bitrate && /(\d+(?:\.\d+)?)\s*Mbps/i.test(part)) {
        const match = part.match(/(\d+(?:\.\d+)?)\s*Mbps/i);
        if (match) {
          bitrate = `${match[1]} MBPS`;
          continue;
        }
      }
      if (
        !resolution &&
        /^(8K|4K|2K|\d{3,4}P)$/i.test(part)
      ) {
        resolution = normalizeResolution(part);
        continue;
      }
      addExtra(part);
    }

    if (!dimensions) {
      const dimMatch = quality.match(/(\d{2,4})\s*[×xX*]\s*(\d{2,4})/);
      if (dimMatch) dimensions = `${dimMatch[1]}×${dimMatch[2]}`;
    }
    if (!fps) {
      const fpsMatch = quality.match(/(\d+)\s*(?:fps|帧)/i);
      if (fpsMatch) fps = `${fpsMatch[1]}FPS`;
    }
    if (!codec) {
      const codecMatch = quality.match(/\b(HEVC|H\.?265|H\.?264|AV1|VP9)\b/i);
      if (codecMatch) codec = normalizeCodec(codecMatch[1]);
    }
    if (!bitrate) {
      const bitrateMatch = quality.match(/(\d+(?:\.\d+)?)\s*Mbps/i);
      if (bitrateMatch) bitrate = `${bitrateMatch[1]} MBPS`;
    }
  }

  if (!resolution && dimensions) resolution = resolutionFromDimensions(dimensions);

  return {
    format,
    resolution: resolution || undefined,
    dimensions: dimensions || undefined,
    fps: fps || undefined,
    codec: codec || undefined,
    bitrate: bitrate || undefined,
    size: size || undefined,
    extras,
  };
}

export function getQualityShortLabel(dl: QualityMetaSource) {
  const meta = parseMediaQualityMeta(dl);
  return meta.resolution || meta.format || "";
}

export function buildPreviewBadgeText(dl: QualityMetaSource, previewWord = "预览") {
  const meta = parseMediaQualityMeta(dl);
  const label = meta.resolution || meta.format;
  const details = [label, meta.dimensions && meta.resolution ? meta.dimensions : ""]
    .filter(Boolean)
    .join(" · ");
  return details ? `${previewWord} ${details}` : previewWord;
}

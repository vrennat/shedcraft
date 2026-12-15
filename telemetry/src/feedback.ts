import { z } from "zod";
import { installId } from "./schema";

export const maxFeedbackBody = 3 * 1024 * 1024;
export const maxTextLength = 5_000;
export const maxScreenshotBytes = 2 * 1024 * 1024;

const png = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const jpeg = [0xff, 0xd8, 0xff];

const base64 = /^[A-Za-z0-9+/]*={0,2}$/;

export type Screenshot = { type: "image/png" | "image/jpeg"; bytes: Uint8Array };

/** Decodes base64 and checks the size and the file signature against the declared type. */
function decode(data: string, type: Screenshot["type"]): Screenshot | null {
  // Bound the text before decoding so an oversized value never allocates.
  if (data.length > Math.ceil(maxScreenshotBytes / 3) * 4 || data.length % 4 !== 0) return null;
  if (!base64.test(data)) return null;
  const bytes = Uint8Array.from(atob(data), c => c.charCodeAt(0));
  if (bytes.byteLength === 0 || bytes.byteLength > maxScreenshotBytes) return null;
  const magic = type === "image/png" ? png : jpeg;
  return magic.every((b, i) => bytes[i] === b) ? { type, bytes } : null;
}

const song = z.strictObject({
  seconds: z.int().min(0).max(86_400),
  bpm: z.number().min(20).max(400),
  key: z.string().regex(/^[A-G][#b]? (?:major|minor)$/).nullable(),
});

export const feedback = z.strictObject({
  schemaVersion: z.literal(1),
  installId,
  // Trimmed text, with tabs and newlines allowed and other control characters refused.
  text: z.string().max(maxTextLength * 2).transform(t => t.trim())
    .pipe(z.string().min(1).max(maxTextLength).regex(/^(?:[^\p{Cc}]|[\t\n\r])*$/u)),
  screenshot: z.strictObject({
    type: z.enum(["image/png", "image/jpeg"]),
    data: z.string(),
  }).nullable(),
  metadata: z.strictObject({
    appVersion: z.string().regex(/^0\.\d{1,4}(?:\.\d{1,4})?$/),
    build: z.string().regex(/^\d{1,9}$/),
    osVersion: z.string().regex(/^\d{1,2}\.\d{1,2}(?:\.\d{1,2})?$/),
    hardwareModel: z.string().regex(/^(?:Virtual)?(?:Mac|MacBookAir|MacBookPro|Macmini|MacPro|iMac)\d{1,2},\d{1,2}$/),
    screen: z.enum(["home", "song", "chart", "piano_roll"]),
    song: song.nullable(),
  }),
});

export type Feedback = Omit<z.infer<typeof feedback>, "screenshot"> & { screenshot: Screenshot | null };

/** Parses the body and decodes its screenshot. Null means invalid. */
export function parseFeedback(value: unknown): Feedback | null {
  const parsed = feedback.safeParse(value);
  if (!parsed.success) return null;
  const { screenshot, ...rest } = parsed.data;
  if (screenshot === null) return { ...rest, screenshot: null };
  const image = decode(screenshot.data, screenshot.type);
  return image ? { ...rest, screenshot: image } : null;
}

import { z } from "zod";

export const installId = z.uuidv4().toLowerCase();

const maxOccurrences = 1_000;
const count = z.int().min(1).max(maxOccurrences);
const durationMs = z.int().min(0).max(86_400_000);
const model = z.enum(["beat_this_small0", "basic_pitch", "htdemucs_v4_4stem", "btc", "roformer"]);

// Check lengths before Zod builds a validation error for every invalid element.
function boundedArray<T extends z.ZodType>(item: T, max: number) {
  return z.array(z.unknown()).max(max).pipe(z.array(item));
}

const event = z.discriminatedUnion("name", [
  z.strictObject({
    name: z.literal("crash"),
    kind: z.enum(["signal", "exception", "other"]),
    count,
  }),
  z.strictObject({ name: z.literal("hang"), maxDurationMs: durationMs, count }),
  z.strictObject({ name: z.literal("audio_overload"), count }),
  z.strictObject({
    name: z.literal("timing"),
    operation: z.enum(["open", "separation", "analysis"]),
    durationMs,
  }),
  z.strictObject({
    name: z.literal("stretch_engine"),
    engine: z.enum(["signalsmith", "bungee", "au_time_pitch"]),
  }),
  z.strictObject({
    name: z.literal("installed_models"),
    models: boundedArray(model, model.options.length).refine(ids => new Set(ids).size === ids.length),
  }),
  z.strictObject({
    name: z.literal("feature_use"),
    feature: z.enum([
      "play", "loop", "stretch", "pitch_shift", "marker", "export", "stem_mix",
      "drum_lock", "mic_restart", "beats", "chords", "sections", "transcribe", "youtube",
    ]),
    count,
  }),
]);

export const batch = z.strictObject({
  schemaVersion: z.literal(1),
  installId,
  appVersion: z.string().regex(/^0\.\d{1,4}(?:\.\d{1,4})?$/),
  osVersion: z.string().regex(/^\d{1,2}\.\d{1,2}(?:\.\d{1,2})?$/),
  hardwareModel: z.string().regex(/^(?:Mac|MacBookAir|MacBookPro|Macmini|MacPro|iMac)\d{1,2},\d{1,2}$/),
  events: boundedArray(event, 50).refine(events =>
    events.length > 0 &&
    events.reduce((sum, e) => sum + ("count" in e ? e.count : 1), 0) <= maxOccurrences
  ),
});

export type Batch = z.infer<typeof batch>;

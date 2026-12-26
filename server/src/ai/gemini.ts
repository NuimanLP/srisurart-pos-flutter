import type { AiConfig } from '../config/config.js';
import { suggestionPrompt, suggestionSchema } from './product-suggestion.js';

/**
 * One `generateContent` call to Google. The request was checked against the real API on 2026-12-26
 * (nine product photos), except `store`, which is from the reference:
 * https://aistudio.google.com/api-reference/generate-content
 */
export function askGemini(
  ai: AiConfig,
  jpeg: Buffer,
  categories: string[],
  signal: AbortSignal,
): Promise<Response> {
  return fetch(`${ai.baseUrl}/v1beta/models/${ai.model}:generateContent`, {
    method: 'POST',
    // The only place the key goes.
    headers: { 'content-type': 'application/json', 'x-goog-api-key': ai.apiKey! },
    redirect: 'error',
    signal,
    body: JSON.stringify({
      // Paid projects keep every request in Google's logs unless told not to.
      store: false,
      systemInstruction: { parts: [{ text: suggestionPrompt(categories) }] },
      contents: [
        {
          role: 'user',
          parts: [
            { inlineData: { mimeType: 'image/jpeg', data: jpeg.toString('base64') } },
            { text: 'Fill the form.' },
          ],
        },
      ],
      generationConfig: {
        temperature: 0,
        maxOutputTokens: 400,
        responseMimeType: 'application/json',
        responseJsonSchema: suggestionSchema(categories),
        thinkingConfig: { thinkingLevel: 'minimal' },
      },
    }),
  });
}

interface GeminiBody {
  candidates?: { finishReason?: unknown; content?: { parts?: { text?: unknown }[] } }[];
  promptFeedback?: { blockReason?: unknown };
  error?: { status?: unknown };
}

/** The model's text, or a reason for our log. No reason carries a message of Google's or the model's. */
export function readGemini(httpStatus: number, body: string): { text: string } | { reason: string } {
  let raw: GeminiBody | null = null;
  try {
    raw = JSON.parse(body) as GeminiBody | null;
  } catch {
    // a proxy's HTML: the HTTP status says enough
  }
  if (httpStatus !== 200) {
    // A key that is not valid at all is a 400 with this reason; a blocked or leaked one is a 403.
    const keyRefused = httpStatus === 401 || httpStatus === 403 || body.includes('API_KEY_INVALID');
    return {
      reason: `Gemini HTTP ${httpStatus}${word(raw?.error?.status)}${keyRefused ? ': check AI_GEMINI_API_KEY' : ''}`,
    };
  }
  const candidate = raw?.candidates?.[0];
  // Anything but STOP is cut off (MAX_TOKENS) or blocked (SAFETY, …); a blocked photo has no candidate.
  if (candidate?.finishReason !== 'STOP') {
    return {
      reason: `Gemini gave no answer${word(candidate?.finishReason ?? raw?.promptFeedback?.blockReason)}`,
    };
  }
  const parts = candidate.content?.parts;
  if (!Array.isArray(parts)) return { text: '' };
  return { text: parts.map((p) => (typeof p?.text === 'string' ? p.text : '')).join('') };
}

/** One of Google's code words (`RESOURCE_EXHAUSTED`) with a space before it; anything else is dropped. */
function word(value: unknown): string {
  return typeof value === 'string' && /^[A-Z_]{1,40}$/.test(value) ? ` ${value}` : '';
}

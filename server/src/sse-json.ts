const SSE_UNICODE_LINE_BREAKS = /[\u0085\u2028\u2029]/g;

/**
 * Serialize JSON for Server-Sent Events `data:` lines.
 * Escapes Unicode line/paragraph separators (U+0085, U+2028, U+2029) so
 * Unicode-aware line splitters never break a single JSON payload mid-frame.
 */
export function stringifySSEJson(value: unknown): string {
  return JSON.stringify(value).replace(SSE_UNICODE_LINE_BREAKS, char =>
    char === '\u2028' ? '\\u2028' : char === '\u2029' ? '\\u2029' : '\\u0085'
  );
}

import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { PRODUCT_SUGGESTION_ROUTE } from '../ai/ai.controller.js';

/**
 * The AI suggestion route needs an optional machine that is often off and slow by nature. Left in
 * any part of an API-health expression it either raises a false alarm (errors, latency) or dilutes
 * a real one (totals, traffic gates), so every selector must leave it out — and only there.
 */
const deploy = (path: string) =>
  readFileSync(new URL(`../../../deploy/grafana/${path}`, import.meta.url), 'utf8');
const ALERTS = deploy('provisioning/alerting/pos-alerts.yml');
const FILTER = `route!="${PRODUCT_SUGGESTION_ROUTE}"`;

const rule = (uid: string) => ALERTS.split(/^ {6}- uid: /m).find((r) => r.startsWith(`${uid}\n`) || r.startsWith(`${uid}\r`)) ?? '';
const selectors = (text: string) => text.match(/http_request(?:s_total|_duration_seconds_bucket)(?:\{[^}]*\})?/g) ?? [];

interface Panel { id: number; panels?: Panel[]; targets?: { expr?: string }[] }
const panels = new Map<number, string[]>();
const collect = (list: Panel[]) => {
  for (const p of list) {
    panels.set(p.id, (p.targets ?? []).flatMap((t) => (t.expr ? [t.expr] : [])));
    collect(p.panels ?? []);
  }
};
collect((JSON.parse(deploy('dashboards/pos-overview.json')) as { panels: Panel[] }).panels);

describe('API health expressions leave the AI suggestion route out', () => {
  it.each([['pos-api-5xx-ratio', 3], ['pos-api-p95-latency', 2]])('rule %s, in all %i selectors', (uid, n) => {
    const found = selectors(rule(uid));
    expect(found).toHaveLength(n);
    for (const s of found) expect(s).toContain(FILTER);
  });

  // Success rate and p95, overall (4, 5) and for writes (28, 29) — the route is a POST.
  it.each([4, 5, 28, 29])('overview panel %i', (id) => {
    const found = selectors(panels.get(id)!.join('\n')).filter((s) => !s.includes('method=~"GET|HEAD"'));
    expect(found.length).toBeGreaterThan(0);
    for (const s of found) expect(s).toContain(FILTER);
  });

  it('a real 5xx of the route itself has its own rule', () => {
    const found = selectors(rule('pos-ai-route-error'));
    expect(found.length).toBeGreaterThan(0);
    for (const s of found) {
      expect(s).toContain(`route="${PRODUCT_SUGGESTION_ROUTE}"`);
      expect(s).toContain('status_code=~"5..",status_code!~"503|504"');
    }
  });
});

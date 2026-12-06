/**
 * The recorder's copies of what the server decides, held to the server
 * (WEB-17, FRONT3-10).
 *
 * activity.ts trims a batch to what POST /activity/events takes rather than
 * have the whole batch refused (422): events per batch, the longest subject,
 * the most items, the largest drop count. Each is a copy of a bound in
 * models/activity.py, and a copy nothing checks drifts the day the server's
 * changes. So each is read from the model's source here. The same for the
 * routes that name something, which routeOf masks: they are the `{param}`
 * paths of the server's openapi.json snapshot, no more and no fewer.
 */
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { expect, it } from "vitest";
import {
  BATCH,
  DROP_COUNT_MAX,
  ITEMS_MAX,
  ROUTE_TEMPLATES,
  SUBJECT_MAX,
  routeOf,
} from "./activity";

const frontend = join(
  import.meta.dirname,
  "..",
  "..",
  "python",
  "uqf_frontend",
);
const models = readFileSync(
  join(frontend, "src", "uqf_frontend", "models", "activity.py"),
  "utf8",
);

/** The source of `class name(...)`: up to the next top-level statement. */
function classBody(name: string): string {
  const start = models.indexOf(`class ${name}(`);
  expect(start, `models/activity.py defines ${name}`).toBeGreaterThan(-1);
  const rest = models.slice(start + 1);
  const end = rest.search(/\n(?:class |def |[A-Za-z_]+ *=)/);
  return end < 0 ? rest : rest.slice(0, end);
}

/** The number a field's `Field(...)` gives `bound` (max_length, le), as
 *  Python writes it - underscores allowed. */
function bound(cls: string, field: string, key: string): number {
  const line = classBody(cls)
    .split("\n")
    .find((text) => new RegExp(`^\\s+${field}:`).test(text));
  expect(line, `${cls}.${field}`).toBeDefined();
  const found = new RegExp(`\\b${key}=([0-9_]+)`).exec(line!);
  expect(found, `${cls}.${field} has ${key}=`).not.toBeNull();
  return Number(found![1].replaceAll("_", ""));
}

it("sends no more events in a batch than ActivityBatchRequest takes", () => {
  expect(BATCH).toBe(bound("ActivityBatchRequest", "events", "max_length"));
});

it("cuts a subject and items where BrowserEventIn and ActivityItem do", () => {
  expect(SUBJECT_MAX).toBe(bound("BrowserEventIn", "subject", "max_length"));
  expect(SUBJECT_MAX).toBe(bound("ActivityItem", "subject", "max_length"));
  expect(ITEMS_MAX).toBe(bound("BrowserEventIn", "items", "max_length"));
});

it("splits a drop count where BrowserDropIn stops taking it", () => {
  expect(DROP_COUNT_MAX).toBe(bound("BrowserDropIn", "count", "le"));
});

it("masks every route of the API that names something, and only those", () => {
  const snapshot = JSON.parse(
    readFileSync(join(frontend, "tests", "openapi.json"), "utf8"),
  ) as { paths: Record<string, unknown> };
  const named = Object.keys(snapshot.paths).filter((path) =>
    path.includes("{"),
  );
  expect([...ROUTE_TEMPLATES].sort()).toEqual(named.sort());
});

it("records a route's template: a target named in lower case is masked, a lifecycle verb kept", () => {
  expect(routeOf("/services/prod/files?path=x")).toBe("/services/*/files");
  expect(routeOf("/services/prod-eu/files")).toBe("/services/*/files");
  expect(routeOf("/services/staging/config/pushes")).toBe(
    "/services/*/config/pushes",
  );
  expect(routeOf("/services/box/config/pushes/abc/diff")).toBe(
    "/services/*/config/pushes/*/diff",
  );
  expect(routeOf("/control/processes/rdb/config")).toBe(
    "/control/processes/*/config",
  );
  expect(routeOf("/charts/markout_curve")).toBe("/charts/*");
  expect(routeOf("/control/lifecycle/stop")).toBe("/control/lifecycle/stop");
  expect(routeOf("/control/lifecycle/reboot")).toBe("/control/lifecycle/*");
  expect(routeOf("/ops/processes")).toBe("/ops/processes");
  expect(routeOf("/me/capabilities")).toBe("/me/capabilities");
});

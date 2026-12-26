// /query, /coverage and /catalog, and the filter values the Desk sends.

import { parseJson, type Pollable, type Row } from "./client";

/** The column types the server reports: catalog.QType, held to this list by
 *  test_api_types.py. A new type needs a branch in filterValue. */
export type ColumnType =
  | "symbol"
  | "timestamp"
  | "timespan"
  | "float"
  | "long"
  | "int"
  | "short"
  | "boolean"
  | "date"
  | "time"
  | "char"
  | "guid"
  | "list";
export interface Column {
  name: string;
  type: ColumnType;
  filterable: boolean;
  /** The operators a filter on this column takes: empty when it is not
   *  filterable, and only eq, in and ne on a guid (FRONTPY3-7). */
  operators: string[];
  /** Decimal places this column is shown with, resolved server-side from the
   * column, then its table, then its type. Null means show it as it arrives. */
  decimals: number | null;
}
export interface Catalog {
  tables: { name: string; description: string; columns: Column[] }[];
  operators: string[];
  /** The most rows a query returns, whatever its limit asks
   *  (UQF_FRONTEND_MAX_ROWS): what the Desk bounds its row limit by. */
  max_rows: number;
}
export interface CoverageRequest {
  dataset: string;
  // The coverage slice to ask about. "" is the sentinel for a dataset with
  // no slice dimension - not "any slice". The gateway requires the field,
  // because a coverage read that omits it aggregates across every slice and
  // reports a range published for one symbol as covered for all of them
  // (#185). `slice`, as `uqs data diff --slice`: a partition is a date (#2261).
  slice: string;
  source_version: string;
  range_from: string;
  range_to: string;
}
export interface Interval {
  range_from: string;
  range_to: string;
}
export interface Coverage extends Pollable {
  dataset: string;
  source_version: string;
  covered: Interval[];
  requested: Interval | null;
  gaps: Interval[];
  complete: boolean;
}
/** Where a query reads - models.Tier, held to it by test_api_types.py. */
export type Tier = "rdb" | "hdb" | "both";
/** A filter operator - models.Filter.op, held to it by test_api_types.py. */
export type FilterOp = "eq" | "ne" | "lt" | "le" | "gt" | "ge" | "in";
/** Every FilterOp, in the order a picker offers them. A Record, so the type
 *  checker refuses a FilterOp missing here. */
const FILTER_OP_SET: Record<FilterOp, true> = {
  eq: true,
  ne: true,
  lt: true,
  le: true,
  gt: true,
  ge: true,
  in: true,
};
export const FILTER_OPS = Object.keys(FILTER_OP_SET) as readonly FilterOp[];
/** One predicate of a query - models.Filter. The request bodies below are
 * held to their models field for field by test_api_types.py, and the server
 * refuses a key it does not know (#1361): a renamed field is a failing test
 * and a 422, never a default the server quietly fills in. */
export interface QueryFilter {
  column: string;
  op: FilterOp;
  value: unknown;
}
export interface QueryInput {
  table: string;
  tier: Tier;
  limit: number;
  filters: QueryFilter[];
  require_coverage?: CoverageRequest;
}
export interface QueryResult extends Pollable {
  table: string;
  tier: Tier;
  rows: Row[];
  row_count: number;
  /** Rows may exist that were not returned, whatever cut them (#2220). */
  truncated: boolean;
  /** What cut them: the caller's `limit`, a server row cap, or the time window
   *  the query policy gives a read with no start. */
  cut_by: "limit" | "max_rows" | "policy" | "window" | null;
  /** Where that window began, when older dates are stored: set beside any
   *  `cut_by`, as a row cap can cut the same read. */
  window_from: string | null;
}

export function filterValue(
  raw: string,
  column: Column,
  operator: string,
): unknown {
  const scalar = (value: unknown): unknown => {
    if (["float", "long", "int", "short", "timespan"].includes(column.type)) {
      if (
        !["number", "string"].includes(typeof value) ||
        value === null ||
        String(value).trim() === ""
      )
        throw new Error("Enter a number.");
      const span =
        column.type === "timespan" ? qTimespan(String(value)) : undefined;
      const number =
        span !== undefined ? Number(span) : decimal(value as number | string);
      // A long or timespan past 2^53 is sent as its exact digits, which no
      // JavaScript number holds (WEB-4); the server holds it to its range.
      if (column.type === "long" || column.type === "timespan") {
        const exact = exactLong(span !== undefined ? span.toString() : value);
        if (exact !== undefined) return exact;
      }
      // A timespan is a whole number of nanoseconds (#1329): a fraction has
      // nowhere to go, and past 2^53 a JavaScript number is not the one typed.
      if (
        !Number.isFinite(number) ||
        (["long", "int", "short", "timespan"].includes(column.type) &&
          !Number.isSafeInteger(number))
      )
        throw new Error(
          column.type === "timespan"
            ? "Enter a whole number of nanoseconds, or a timespan like 0D00:00:01.5."
            : "Enter a valid number (a whole number for long, int and short columns).",
        );
      return number;
    }
    // Trimmed where whitespace cannot be part of the value, in an `eq` and an
    // `in` alike; a symbol or string is sent as typed.
    if (
      typeof value === "string" &&
      ["boolean", "timestamp", "date", "time"].includes(column.type)
    )
      value = value.trim();
    if (column.type === "boolean") {
      if (value === true || value === "true") return true;
      if (value === false || value === "false") return false;
      throw new Error("Enter true or false.");
    }
    if (typeof value !== "string") throw new Error("Enter a string value.");
    if (column.type === "timestamp") validateTime(value);
    if (column.type === "date" && !/^\d{4}-\d{2}-\d{2}$/.test(value))
      throw new Error("Use a date like 2026-09-16.");
    if (
      column.type === "time" &&
      !/^\d{2}:\d{2}:\d{2}(\.\d{1,3})?$/.test(value)
    )
      throw new Error(
        "Use a time like 14:30:00 or 14:30:00.250 (milliseconds).",
      );
    return value;
  };
  if (operator !== "in") return scalar(raw);
  return jsonList(raw).map(scalar);
}
/** An `in` filter's values: a non-empty JSON list, or a readable refusal -
 *  never JSON.parse's own SyntaxError (WEB-5). The Desk and Compare share it. */
export function jsonList(raw: string): unknown[] {
  let values: unknown;
  try {
    values = parseJson(raw);
  } catch {
    values = null;
  }
  if (!Array.isArray(values) || values.length === 0)
    throw new Error('Use a non-empty JSON list, e.g. ["EURUSD", "GBPUSD"].');
  return values;
}
/** JSON.rawJSON where the browser has it: a value JSON.stringify writes as
 *  the text given. */
const rawJSON = (JSON as unknown as { rawJSON?: (text: string) => unknown })
  .rawJSON;
/** A whole number past 2^53, as JSON that writes its own digits - or
 *  undefined when `value` is not one, or the browser cannot send it so. */
function exactLong(value: unknown): unknown {
  if (typeof value !== "string" || !rawJSON) return undefined;
  const digits = value.trim();
  if (!/^-?\d+$/.test(digits) || Number.isSafeInteger(Number(digits)))
    return undefined;
  return rawJSON(BigInt(digits).toString());
}
/** A decimal number as typed, or NaN. Not Number(): it reads `0x1F`,
 *  `0b101` and `0o17` as 31, 5 and 15, which q and the server would refuse
 *  as typed (#2587). */
function decimal(value: number | string): number {
  if (typeof value === "number") return value;
  return /^\s*-?\d+(\.\d+)?([eE][+-]?\d+)?\s*$/.test(value)
    ? Number(value)
    : Number.NaN;
}
/** A q timespan literal - 0D00:00:00.000001234, as the Desk shows one - as
 *  nanoseconds, or undefined when `value` is not one (a plain number of
 *  nanoseconds is read by the caller). Exact: summed as a BigInt. */
export function qTimespan(value: string): bigint | undefined {
  const parts = /^(-)?(\d+)D(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?$/.exec(
    value.trim(),
  );
  if (!parts) return undefined;
  const [, sign, days, hours, minutes, seconds, fraction] = parts;
  // q refuses 0D00:61:00 with 'parse; never read it as 61 minutes (#2587)
  if (Number(hours) > 23 || Number(minutes) > 59 || Number(seconds) > 59)
    return undefined;
  const ns =
    ((BigInt(days) * 24n + BigInt(hours)) * 60n + BigInt(minutes)) * 60n +
    BigInt(seconds);
  const total = ns * 1_000_000_000n + BigInt((fraction ?? "").padEnd(9, "0"));
  return sign ? -total : total;
}
/** An aware instant as the server's instants.py reads one: an ISO-8601 date
 *  and time, a fraction of up to nine digits, and an offset - `Z` (upper
 *  case: Python's fromisoformat refuses `z`), or ±HH, ±HHMM or ±HH:MM. */
const AWARE =
  /^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(?:[.,](\d{1,9}))?(Z|[+-]\d{2}(?::?\d{2})?)$/;
/** `value` as nanoseconds since 1970, exactly, or null for what the server
 *  would refuse - including a day its month does not have (2026-02-30),
 *  which Date.parse rolls into the next month (#3186). Exact: the server
 *  takes nine fractional digits (#1371), and Date.parse stops at the
 *  millisecond, so two bounds within one would read as an empty range. */
function instant(value: string): bigint | null {
  const parts = AWARE.exec(value);
  if (!parts) return null;
  const [, y, mo, d, h, mi, s, fraction, zone] = parts;
  const [year, month, day] = [Number(y), Number(mo), Number(d)];
  const [hours, minutes, seconds] = [Number(h), Number(mi), Number(s)];
  const date = new Date(0);
  date.setUTCFullYear(year, month - 1, day);
  if (
    year < 1 ||
    date.getUTCFullYear() !== year ||
    date.getUTCMonth() !== month - 1 ||
    date.getUTCDate() !== day ||
    hours > 23 ||
    minutes > 59 ||
    seconds > 59
  )
    return null;
  let offset = 0;
  if (zone !== "Z") {
    const digits = zone.slice(1).replace(":", "");
    const [oh, om] = [Number(digits.slice(0, 2)), Number(digits.slice(2) || 0)];
    if (oh > 23 || om > 59) return null;
    offset = (zone.startsWith("-") ? -1 : 1) * (oh * 60 + om) * 60;
  }
  const whole =
    date.getTime() / 1000 + hours * 3600 + minutes * 60 + seconds - offset;
  return (
    BigInt(whole) * 1_000_000_000n + BigInt((fraction ?? "").padEnd(9, "0"))
  );
}
/** How fine a bound the receiving route carries: "ns" for a q timestamp,
 *  "us" where the server turns it into a datetime (/activity, /compare),
 *  which refuses anything finer than a microsecond (WEB3-12). */
export type Precision = "ns" | "us";
export function validateTime(value: string, precision: Precision = "ns") {
  const at = instant(value);
  if (at === null)
    throw new Error(
      "Use an ISO timestamp with a timezone, e.g. 2026-09-16T00:00:00Z.",
    );
  if (precision === "us" && at % 1000n !== 0n)
    throw new Error(
      `${value} is finer than a microsecond; use at most six fractional digits.`,
    );
}
/** A half-open window [from, to): two aware instants, the end after the
 *  start - the one check the Coverage, Desk, Compare and Activity forms
 *  share, so none sends a window the server would refuse (WEB-2), at the
 *  precision the receiving route carries. */
export function validateWindow(
  from: string,
  to: string,
  precision: Precision = "ns",
) {
  validateTime(from, precision);
  validateTime(to, precision);
  if (instant(from)! >= instant(to)!)
    throw new Error("Range end must be after range start.");
}
/** The coverage request to send, trimmed - or why it cannot be sent. The
 *  trimmed fields are the ones checked AND the ones sent: a stray space
 *  reached q as part of the symbol, named a dataset that does not exist and
 *  answered "Gaps found" for the whole window (WEB3-5). */
export function validateRange(value: CoverageRequest): CoverageRequest {
  const range = {
    ...value,
    dataset: value.dataset.trim(),
    slice: value.slice.trim(),
    source_version: value.source_version.trim(),
    range_from: value.range_from.trim(),
    range_to: value.range_to.trim(),
  };
  if (!range.dataset || !range.source_version)
    throw new Error("Dataset and source version are required.");
  validateWindow(range.range_from, range.range_to);
  return range;
}

import { expect, it, vi } from "vitest";
import {
  DEFAULT_REQUEST_TIMEOUT_MS,
  adoptRequestTimeout,
  errorBody,
  parseJson,
  request,
  requestTimeout,
} from "./api/client";
import {
  filterValue,
  validateRange,
  validateTime,
  validateWindow,
  type Column,
  type ColumnType,
} from "./api/query";
const column = (type: ColumnType): Column => ({
  name: "value",
  type,
  filterable: true,
  operators: ["eq", "in"],
  decimals: null,
});
it("sends typed numbers, booleans and lists; preserves symbol text without query interpolation", () => {
  expect(filterValue("1.25", column("float"), "eq")).toBe(1.25);
  expect(filterValue("[1,2]", column("long"), "in")).toEqual([1, 2]);
  expect(filterValue("false", column("boolean"), "eq")).toBe(false);
  expect(filterValue("EURUSD;delete from trades", column("symbol"), "eq")).toBe(
    "EURUSD;delete from trades",
  );
  expect(() => filterValue("", column("float"), "eq")).toThrow();
  expect(() => filterValue("1.2", column("long"), "eq")).toThrow();
  expect(() => filterValue("[true]", column("long"), "in")).toThrow();
});
it("coerces the int, short, date and time columns the scaffold can create (#1364)", () => {
  expect(filterValue("5", column("int"), "eq")).toBe(5);
  expect(filterValue("[1,2]", column("short"), "in")).toEqual([1, 2]);
  expect(() => filterValue("1.5", column("int"), "eq")).toThrow();
  expect(filterValue("2026-09-16", column("date"), "eq")).toBe("2026-09-16");
  expect(() => filterValue("16/09/2026", column("date"), "eq")).toThrow();
  expect(filterValue("14:30:00.250", column("time"), "ge")).toBe(
    "14:30:00.250",
  );
  expect(() => filterValue("14:30", column("time"), "ge")).toThrow();
});
it("rejects naive and reversed time ranges before requesting coverage", () => {
  const range = {
    dataset: "trades",
    // The sentinel, not an omission: "" means the dataset has no slice
    // dimension. validateRange must accept it, or every unsliced dataset
    // becomes unqueryable (#185).
    slice: "",
    source_version: "v1",
    range_from: "2026-09-16T00:00:00Z",
    range_to: "2026-09-17T00:00:00Z",
  };
  expect(() => validateRange(range)).not.toThrow();
  expect(() =>
    validateRange({ ...range, range_from: "2026-09-16T00:00:00" }),
  ).toThrow(/timezone/);
  expect(() => validateRange({ ...range, range_to: range.range_from })).toThrow(
    /after/,
  );
  expect(() => validateRange({ ...range, source_version: "" })).toThrow(
    /required/,
  );
  // What is checked trimmed is sent trimmed (WEB3-5): " trades " reached q
  // as a symbol with spaces, a dataset that does not exist.
  expect(
    validateRange({
      ...range,
      dataset: " trades ",
      slice: " ",
      source_version: "v1 ",
    }),
  ).toEqual(range);
});
it("sends a timespan as whole nanoseconds, typed either way the Desk shows it", () => {
  // #1329: the server takes nanoseconds and no longer rounds them to the
  // microsecond, so 1234 must leave as 1234 - and a timespan copied from the
  // table, in q's own form, as the same number.
  const span = column("timespan");
  expect(filterValue("1234", span, "eq")).toBe(1234);
  expect(filterValue("0D00:00:00.000001234", span, "eq")).toBe(1234);
  expect(filterValue("0D00:00:01.5", span, "eq")).toBe(1_500_000_000);
  expect(filterValue("-1D02:00:00", span, "eq")).toBe(-93_600_000_000_000);
  expect(filterValue('["0D00:00:00.000001234", 2500]', span, "in")).toEqual([
    1234, 2500,
  ]);
  expect(() => filterValue("1234.5", span, "eq")).toThrow(
    "Enter a whole number of nanoseconds",
  );
  expect(() => filterValue("1e20", span, "eq")).toThrow(
    "Enter a whole number of nanoseconds",
  );
});
it("refuses a number or timespan JavaScript would rewrite (#2587)", () => {
  // Number() reads hex, binary and octal; q and the server read none of them
  for (const typed of ["0x1F", "0b101", "0o17", "1_000", "Infinity"])
    for (const type of ["float", "long"] as const)
      expect(() => filterValue(typed, column(type), "eq")).toThrow();
  expect(filterValue(" -1.5e3 ", column("float"), "eq")).toBe(-1500);
  const span = column("timespan");
  // q refuses 0D00:61:00 with 'parse: never sent as 61 minutes
  for (const typed of ["0D00:61:00", "0D25:00:00", "0D00:00:60"])
    expect(() => filterValue(typed, span, "eq")).toThrow(
      "Enter a whole number of nanoseconds",
    );
  expect(filterValue("0D23:59:59", span, "eq")).toBe(86_399_000_000_000);
});
it("takes a timestamp to the nanosecond, and orders a range by it", () => {
  // #1371: the Desk now shows nine digits. A filter must take that value as
  // shown, and a coverage range 765 ns long is a range - Date.parse, which
  // stops at the millisecond, read it as an empty one.
  const stamp = column("timestamp");
  expect(filterValue("2026-10-14T10:00:00.000001234Z", stamp, "eq")).toBe(
    "2026-10-14T10:00:00.000001234Z",
  );
  const range = {
    dataset: "trades",
    slice: "",
    source_version: "v1",
    range_from: "2026-10-14T10:00:00.000001234Z",
    range_to: "2026-10-14T12:00:00.000001999+02:00",
  };
  expect(() => validateRange(range)).not.toThrow();
  expect(() =>
    validateRange({ ...range, range_to: "2026-10-14T10:00:00.000001234Z" }),
  ).toThrow(/after/);
  expect(() =>
    validateRange({
      ...range,
      range_to: "2026-10-14T12:00:00.000001233+02:00",
    }),
  ).toThrow(/after/);
});
it("takes its request timeout from what /health serves, not a copy of its own (#1370)", async () => {
  const timeout = vi.spyOn(AbortSignal, "timeout");
  vi.stubGlobal(
    "fetch",
    vi.fn(async () => Response.json({ ok: true, request_timeout_seconds: 90 })),
  );
  expect(requestTimeout()).toBe(DEFAULT_REQUEST_TIMEOUT_MS);
  await request("/health", new AbortController().signal);
  expect(requestTimeout()).toBe(90000);
  await request("/health", new AbortController().signal);
  expect(timeout).toHaveBeenLastCalledWith(90000);
  adoptRequestTimeout(undefined);
  adoptRequestTimeout(0);
  expect(requestTimeout()).toBe(90000);
  adoptRequestTimeout(DEFAULT_REQUEST_TIMEOUT_MS / 1000);
});
it("reads every error in the one shape the API answers (#2106)", () => {
  expect(
    errorBody(
      {
        error: "RequestInvalid",
        detail: "query.limit: too small",
        transient: false,
      },
      422,
    ),
  ).toEqual({
    error: "RequestInvalid",
    detail: "query.limit: too small",
    transient: false,
    errors: undefined,
  });
  expect(
    errorBody(
      { error: "GatewayReloading", detail: "eod", transient: true },
      503,
    ).transient,
  ).toBe(true);
  // An answer not in the shape - a proxy's page, or none - names the status.
  expect(errorBody(null, 502).detail).toBe("Request failed (502).");
  // and is transient: only our API says that asking again is no use.
  expect(errorBody(null, 502).transient).toBe(true);
  expect(errorBody({ detail: ["x"] }, 422).detail).toBe(
    "Request failed (422).",
  );
});
it("takes the instants the server takes and refuses the ones it refuses (#3186)", () => {
  // instants.py reads with Python's fromisoformat: `z` and a day the month
  // does not have are refused there, ±HHMM and ±HH are taken - and Date.parse
  // said the opposite of each, rolling 2026-02-30 into March.
  for (const refused of [
    "2026-01-01T00:00:00z",
    "2026-02-30T00:00:00Z",
    "2025-02-29T00:00:00Z",
    "2026-13-01T00:00:00Z",
    "2026-01-01T00:00:60Z",
    "2026-01-01T00:00:00+24:00",
    "2026-01-01T00:00:00",
  ])
    expect(() => validateTime(refused), refused).toThrow(/timezone/);
  for (const taken of [
    "2026-01-01T00:00:00Z",
    "2028-02-29T00:00:00Z",
    "2026-01-01T05:30:00+0530",
    "2026-01-01T05:00:00+05",
    "2026-01-01T00:00:00,5Z",
    "2026-01-01T00:00:00.123456789-00:00",
  ])
    expect(() => validateTime(taken), taken).not.toThrow();
  // /activity and /compare carry a microsecond, no finer (WEB3-12): a ninth
  // digit is refused there, and taken where a q timestamp receives it.
  const fine = "2026-09-11T00:00:00.000000001Z";
  expect(() => validateTime(fine, "us")).toThrow(/finer than a microsecond/);
  expect(() => validateWindow(fine, "2026-09-12T00:00:00Z", "us")).toThrow(
    /finer than a microsecond/,
  );
  expect(() =>
    validateTime("2026-09-11T00:00:00.123456000Z", "us"),
  ).not.toThrow();
  expect(() => validateWindow(fine, "2026-09-12T00:00:00Z")).not.toThrow();
  // +0530 is read as the offset it is, not dropped: these are one instant
  const range = {
    dataset: "trades",
    slice: "",
    source_version: "v1",
    range_from: "2026-01-01T00:00:00Z",
    range_to: "2026-01-01T05:30:00+0530",
  };
  expect(() => validateRange(range)).toThrow(/after/);
  expect(() =>
    validateRange({ ...range, range_to: "2026-01-01T05:30:00.000000001+0530" }),
  ).not.toThrow();
});

it("refuses a malformed in-list in words, not JSON.parse's SyntaxError (WEB-5)", () => {
  for (const raw of ["EURUSD,GBPUSD", "[", "[]", "{}"])
    expect(() => filterValue(raw, column("symbol"), "in"), raw).toThrow(
      'Use a non-empty JSON list, e.g. ["EURUSD", "GBPUSD"].',
    );
});

it("sends a long past 2^53 with the digits typed, in a filter and an in-list (WEB-4)", () => {
  const big = "1789516800123456789";
  expect(
    JSON.stringify({ value: filterValue(big, column("long"), "eq") }),
  ).toBe(`{"value":${big}}`);
  expect(
    JSON.stringify({ value: filterValue(`[${big}, 5]`, column("long"), "in") }),
  ).toBe(`{"value":[${big},5]}`);
  // an int or a short has no such value: still refused
  expect(() => filterValue(big, column("int"), "eq")).toThrow("whole number");
  expect(() => filterValue("1.5", column("long"), "eq")).toThrow(
    "whole number",
  );
});

it("parses a whole number past 2^53 as its own digits (WEB-4)", () => {
  expect(parseJson('{"seq":1789516800123456789,"n":5,"x":1e300}')).toEqual({
    seq: "1789516800123456789",
    n: 5,
    x: 1e300,
  });
});

it("sends a timespan past 2^53 ns exactly, typed as the Desk shows it or as digits", () => {
  // ~104 days: the Desk shows it as a timespan (#3344), so it can be filtered on
  const span = column("timespan");
  for (const typed of ["200D00:00:00.000000000", "17280000000000000"])
    expect(JSON.stringify({ value: filterValue(typed, span, "eq") })).toBe(
      '{"value":17280000000000000}',
    );
  expect(
    JSON.stringify({
      value: filterValue("-200D00:00:00.000000001", span, "eq"),
    }),
  ).toBe('{"value":-17280000000000001}');
});

it("trims a value only where whitespace cannot be part of it, in eq and in alike", () => {
  const stamp = column("timestamp");
  expect(filterValue(" 2026-10-14T10:00:00Z ", stamp, "eq")).toBe(
    "2026-10-14T10:00:00Z",
  );
  expect(filterValue('[" 2026-10-14T10:00:00Z "]', stamp, "in")).toEqual([
    "2026-10-14T10:00:00Z",
  ]);
  expect(filterValue(" 5 ", column("long"), "eq")).toBe(5);
  // a symbol is sent as typed: a trailing space may be part of it
  expect(filterValue("EURUSD ", column("symbol"), "eq")).toBe("EURUSD ");
});

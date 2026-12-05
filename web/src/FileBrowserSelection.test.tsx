/**
 * The delete button arms only for entries the listing still shows (#3186).
 *
 * FileTable reports its selection through an effect, and when a refresh
 * empties the directory it is not rendered at all - so nothing reports that
 * the selection is gone. FileBrowser must not rely on it: this stands in a
 * table that reports a selection once and never again.
 */
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { useEffect } from "react";
import { expect, it, vi } from "vitest";
import { FileBrowser } from "./FileBrowser";

vi.mock("./FileTable", () => ({
  FileTable: ({
    onSelectionChange,
  }: {
    onSelectionChange?: (names: string[]) => void;
  }) => {
    useEffect(() => onSelectionChange?.(["config.csv"]), [onSelectionChange]);
    return <p>table</p>;
  },
}));

const listing = {
  target: "box",
  dest: "/srv/uqf",
  path: "",
  parent: null,
  entries: [
    {
      name: "config.csv",
      kind: "file",
      size: 10,
      mtime: null,
      blocked: false,
      reason: null,
    },
  ],
  total: 1,
  truncated: false,
  release: { current: null, release: null, report: null, report_error: null },
};
const ok = (body: unknown) => ({ ok: true, json: async () => body });

it("disarms the delete button when a refresh empties the directory (#3186)", async () => {
  let reads = 0;
  vi.stubGlobal(
    "fetch",
    vi.fn(async () =>
      ok(++reads === 1 ? listing : { ...listing, entries: [], total: 0 }),
    ),
  );
  render(<FileBrowser target="box" onClose={vi.fn()} />);
  expect(
    await screen.findByRole("button", { name: "Delete selected (1)" }),
  ).toBeEnabled();
  await userEvent.click(screen.getByRole("button", { name: "Refresh" }));
  expect(
    await screen.findByText("This directory is empty."),
  ).toBeInTheDocument();
  expect(
    screen.getByRole("button", { name: "Delete selected (0)" }),
  ).toBeDisabled();
  expect(
    screen.queryByRole("list", { name: "Selected paths to delete" }),
  ).not.toBeInTheDocument();
  vi.unstubAllGlobals();
});

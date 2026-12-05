// /health - models/health.py.

import type { SessionLevel } from "./activity";
import type { Pollable } from "./client";

export interface Health extends Pollable {
  /** seconds the browser waits for any request - the server's UQF_FRONTEND_TIMEOUT_SECONDS plus headroom */
  request_timeout_seconds: number;
  ok: boolean;
  /** refused: the gateway answered but refused the identity probe (#3185) */
  gateway: "up" | "reloading" | "unreachable" | "refused" | "wrong_process";
  detail: string | null;
  /** the level a tab records its activity at unless its operator picks another (#2000) */
  activity_level: SessionLevel;
}

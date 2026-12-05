import { useState } from "react";
import { writeToken } from "./api/client";

/** Where the operator types the server's write token, kept in this tab only.
 *
 *  One field, offered wherever a request needs the token: the Control and
 *  Settings views for changes, and the Services view for reads that reach a
 *  deploy target over ssh - which need it in inspection mode too, and for a
 *  caller whose access includes no change at all (#3186). Every copy reads
 *  and writes the one `writeToken`, so a token typed in one view is the one
 *  the others send. */
export function WriteTokenField({
  activity,
  purpose,
}: {
  /** The field's `data-activity` name: where it was used, never its value. */
  activity: string;
  /** What the token is sent with, ending the note under the field. */
  purpose: string;
}) {
  const [token, setToken] = useState(writeToken.get());
  return (
    <>
      <label>
        Write token
        <input
          data-activity={activity}
          type="password"
          autoComplete="off"
          value={token}
          onChange={(e) => {
            setToken(e.target.value);
            writeToken.set(e.target.value);
          }}
        />
      </label>
      <p className="sidebar-note">
        The server&rsquo;s <code>UQF_FRONTEND_WRITE_TOKEN</code>, {purpose}.
        Kept in this tab only.
      </p>
    </>
  );
}

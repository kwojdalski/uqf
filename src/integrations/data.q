// data.q - optional Databento parquet data access, keyed by symbol and
// date. Not loaded by src/init.q: it needs KDB-X's module loader for KX's
// native pq module, and a local
// .env pointing at the data. Load explicitly with `\l src/integrations/data.q`.
//
// Expects DATABENTO_DATA_DIR (from a repo-root .env file, or the OS
// environment) to point at a folder laid out as:
//   <DATABENTO_DATA_DIR>/<SYMBOL>/<SYMBOL>_<YYYY-MM-DD>_raw_mbp-10_us_hours.parquet
// .

\d .qdata

/ Parse a .env-style file into a dict, by the rules uqs's own reader
/ (uqs.stack.envfiles.parse_dotenv, #2395) applies, so a q started directly
/ and one started under uqs read the same values (#2544): blank lines and `#`
/ comments are skipped, an `export` prefix is allowed, the key is stripped,
/ the value is split before it is stripped (#3244), a value in matching
/ quotes is what is between them plus any text glued to the closing one, an
/ unquoted value ends at whitespace then `#` (a space or a tab, #3266), and a
/ line that is not an assignment is skipped. A key
/ written twice keeps its last value. Missing file -> empty dict, so this is
/ safe to call unconditionally at load time.
/ @param file the .env file to parse, e.g. `:.env`
/ @return a symbol!string dict of the parsed key/value pairs
/ @eg .qdata.parseEnv[`:.env]
parseEnv:{[file]
    if[()~key file; :()!()];
    lines:read0 file;
    / a UTF-8 BOM opens a file some editors save; parse_dotenv drops it (#3398), so the first key reads
    if[count lines; if["\357\273\277"~3#first lines; lines[0]:3_first lines]];
    kvs:{x where 0<count each x} parseEnvLine each lines;
    if[0=count kvs; :()!()];
    k:first each kvs;
    (distinct k)#(reverse k)!reverse last each kvs};

/ Whitespace stripped from both ends; q's trim strips spaces only.
/ @param s a string
/ @return s without leading or trailing spaces, tabs, CRs or newlines
/ @eg .qdata.envStrip["\t a \r"]
envStrip:{[s]
    keep:not s in " \t\r\n";
    $[any keep; (first where keep)_(1+last where keep)#s; ""]};

/ One .env line as (key;value), or () when it is not an assignment.
/ @param line a line of a .env file
/ @return a (symbol;string) pair, or () for a blank, comment or non-assignment
/ @eg .qdata.parseEnvLine["export KEY = 'v' # note"]
parseEnvLine:{[line]
    line:envStrip[line];
    if[(0=count line) or "#"=first line; :()];
    if[("export"~6#line) and (6<count line) and line[6] in " \t"; line:envStrip[6_line]];
    i:line?"=";
    if[i=count line; :()];
    k:envStrip[i#line];
    if[(0=count k) or (first[k] in .Q.n) or not all k in .Q.an; :()];
    (`$k;parseEnvValue[(i+1)_line])};

/ A .env value, split before it is stripped as parse_dotenv splits it
/ (#3244): quoted, it is the text between matching quotes plus any text
/ glued to the closing one (`"x"#c` is x#c), when only whitespace or a
/ whitespace-then-`#` comment follows; else it is the text before the first
/ `#` that follows whitespace - parse_dotenv's `\s#`, a tab too (#3266) -
/ stripped, so `A= # note` is empty.
/ @param v the value as written after the `=`, not yet stripped
/ @return the value as uqs reads it
/ @eg .qdata.parseEnvValue[" \"/data/x\"#c # note"]  -> "/data/x#c"
parseEnvValue:{[v]
    s:envStrip[v];
    if[(1<count s) and first[s] in "\"'";
        ends:1+where first[s]=1_s;
        / the tail glued to a closing quote runs to the next whitespace or quote
        tail:{[s;e] r:(e+1)_s; (r in " \t\r\n\"'")?1b}[s] each ends;
        ok:{[s;e;n] r:(n+e+1)_s; (0=count r) or (r[0] in " \t\r\n") and "#"=first envStrip[r]}[s]'[ends;tail];
        if[any ok; j:first where ok; e:ends j; :(1_e#s),tail[j]#(e+1)_s]];
    comment:1+where ((1_v)="#") and (-1_v) in " \t\r\n";
    envStrip[$[count comment; first[comment]#v; v]]};

/ Parsed contents of the repo-root .env file, if present - see parseEnv.
env:parseEnv[`:.env];

/ Look up a config value: the OS environment first, then the parsed .env
/ dict, then the given default.
/ @param k the variable name, e.g. `DATABENTO_DATA_DIR`
/ @param dflt fallback value, or generic null (::) to error if unset
/ @return the string value
/ @throws error naming cfg and k when k isn't set anywhere and no default was given
/ @eg .qdata.cfg[`DATABENTO_DATA_DIR;::]
cfg:{[k;dflt]
    osVal:getenv k;
    if[not osVal~""; :osVal];
    if[k in key env; :env k];
    if[dflt~(::); '"cfg: missing ",string[k]," (set it in .env or the OS environment)"];
    dflt};

/ Root folder for locally-available Databento parquet dumps
/ (DATABENTO_DATA_DIR), one subfolder per symbol.
/ @return the configured folder path, as a string
/ @throws error naming cfg and DATABENTO_DATA_DIR when it isn't set anywhere
/ @eg .qdata.databentoDir[]
databentoDir:{[] cfg[`DATABENTO_DATA_DIR;::]};

/ Expected path to one symbol/date's daily Databento MBP-10 parquet file.
/ @param sym ticker symbol, e.g. `AAPL`
/ @param date a q date, e.g. 2026.02.25
/ @return an hsym (file symbol) - the file need not exist yet
/ @eg .qdata.databentoFile[`AAPL;2026.02.25]
databentoFile:{[sym;date]
    dateStr:ssr[string date;".";"-"];
    symStr:upper string sym;
    `$":",databentoDir[],"/",symStr,"/",symStr,"_",dateStr,"_raw_mbp-10_us_hours.parquet"};

/ Private: the memo cell for pqModule below. Declared BEFORE that function's
/ doc block rather than between it and the definition: a qDoc block belongs to
/ whatever follows it, so sitting in the middle made the docs describe `pqm`
/ while their own @eg named `pqModule`.
/ @private
pqm:(::);

/ KX's official pq module (github kx.com KDB-X distribution), loaded and
/ memoized on first use rather than at file-load time, so simply loading
/ data.q doesn't require a module-capable interpreter.
/ @return the pq module namespace, exposing `.pq` (open file), `.op`/`.rd`
/         (low-level access)
/ @throws if `use` (KDB-X's module loader) is unavailable
/ @eg .qdata.pqModule[][`pq]
pqModule:{[]
    if[pqm~(::); pqm::use`kx.pq];
    pqm};

/ Open one symbol/date's Databento parquet file as a lazy, row-group-pruned
/ virtual table (via pqModule) - select from it like a normal table, e.g.
/   select avg price by 1 xbar ts_event.minute from
/     .qdata.getBySymbolDate[`AAPL;2026.02.25]
/ @param sym ticker symbol, e.g. `AAPL`
/ @param date a q date, e.g. 2026.02.25
/ @return a virtual table handle over the matching parquet file
/ @throws error naming getBySymbolDate, the symbol, the date and the path when no file exists for them
/ @eg .qdata.getBySymbolDate[`AAPL;2026.02.25]
getBySymbolDate:{[sym;date]
    f:databentoFile[sym;date];
    if[()~key f; '"getBySymbolDate: no file for ",string[sym]," on ",string[date],": ",1_string f];
    pqModule[][`pq] f};

\d .

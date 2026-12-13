// test_data.q - tests for src/integrations/data.q. Load src/integrations/data.q, tests/lib/qunit.q
// and tests/lib/support.q before this file.
//
// Only exercises parseEnv/cfg/databentoFile - the pure path/parsing logic.
// getBySymbolDate needs a real KDB-X interpreter (kx.pq module, via `2:`)
// and a local Databento data folder, so it's verified manually rather than
// in this portable suite - see src/integrations/data.q's doc comment.


.qt.qdata.testParseEnvParsesKeyValuePairs:{[t]
    f:hsym `$"/tmp/uqf_test_data_parseenv1_",string[.z.i],".env";
    f 0: ("FOO=bar";"BAZ=1/2/3");
    d:.qdata.parseEnv[f];
    hdel f;
    .qunit.assertEquals[d`FOO;"bar";"plain KEY=VALUE"];
    .qunit.assertEquals[d`BAZ;"1/2/3";"value containing extra `=`-free chars survives untouched"]};

.qt.qdata.testParseEnvIgnoresCommentsAndBlankLines:{[t]
    f:hsym `$"/tmp/uqf_test_data_parseenv2_",string[.z.i],".env";
    f 0: ("# a comment";"";"FOO=bar";"   ");
    d:.qdata.parseEnv[f];
    hdel f;
    .qunit.assertEquals[count d;1;"only the real KEY=VALUE line is kept"];
    .qunit.assertEquals[d`FOO;"bar";"survives alongside comments/blanks"]};

/ #2544: these lines read differently in q than in uqs's parse_dotenv.
.qt.qdata.testParseEnvReadsAsUqsDoes:{[t]
    f:hsym `$"/tmp/uqf_test_data_parseenv3_",string[.z.i],".env";
    f 0: ("DATABENTO_DATA_DIR=\"/data/databento\"";"export OTHER=/x";"SPACED = /y";"COMMENTED=/z # note";
        "SINGLE='a # b'  # c";"HASH=a#b";"not an assignment";"9BAD=1";"SPACED=/last");
    d:.qdata.parseEnv[f];
    hdel f;
    .qunit.assertEquals[key d;`DATABENTO_DATA_DIR`OTHER`SPACED`COMMENTED`SINGLE`HASH;"keys as uqs reads them"];
    .qunit.assertEquals[d`DATABENTO_DATA_DIR;"/data/databento";"the quotes are not part of the value"];
    .qunit.assertEquals[d`OTHER;"/x";"an export prefix is dropped"];
    .qunit.assertEquals[d`SPACED;"/last";"spaces around = are stripped, and the last line wins"];
    .qunit.assertEquals[d`COMMENTED;"/z";"a trailing comment is not part of an unquoted value"];
    .qunit.assertEquals[d`SINGLE;"a # b";"a quoted value keeps a # inside its quotes"];
    .qunit.assertEquals[d`HASH;"a#b";"a # with no space before it is part of the value"]};

.qt.qdata.testParseEnvMissingFileReturnsEmptyDict:{[t]
    d:.qdata.parseEnv[`:/tmp/uqf_test_data_definitely_does_not_exist.env];
    .qunit.assertEmpty[d;"missing .env file -> empty dict, not an error"]};

.qt.qdata.testCfgPrefersOsEnvOverDotEnv:{[t]
    / a conflicting .env entry, so there is something for the OS value to win over (#3270)
    held:.qdata.env;
    `.qdata.env set held,enlist[`UQF_TEST_CFG_KEY]!enlist "from-dot-env";
    setenv[`UQF_TEST_CFG_KEY;"from-os-env"];
    v:@[.qdata.cfg[`UQF_TEST_CFG_KEY;];::;{[e] "threw: ",e}];
    setenv[`UQF_TEST_CFG_KEY;""];
    `.qdata.env set held;
    .qunit.assertEquals[v;"from-os-env";"OS environment wins over the .env entry"]};

.qt.qdata.testCfgReadsDotEnvWhenTheOsHasNoValue:{[t]
    held:.qdata.env;
    `.qdata.env set held,enlist[`UQF_TEST_CFG_KEY_DOT_ENV_ONLY]!enlist "from-dot-env";
    v:@[.qdata.cfg[`UQF_TEST_CFG_KEY_DOT_ENV_ONLY;];"the-default";{[e] "threw: ",e}];
    `.qdata.env set held;
    .qunit.assertEquals[v;"from-dot-env";"a .env entry wins over the default when the OS has none"]};

.qt.qdata.testCfgFallsBackToDefaultWhenUnset:{[t]
    v:.qdata.cfg[`UQF_TEST_CFG_KEY_NEVER_SET;"the-default"];
    .qunit.assertEquals[v;"the-default";"falls back to the caller-supplied default"]};

.qt.qdata.testCfgErrorsWhenUnsetAndNoDefault:{[t]
    wrapper:{[dummy] .qdata.cfg[`UQF_TEST_CFG_KEY_NEVER_SET;::]};
    .qunit.assertThrows[wrapper;::;"cfg: missing UQF_TEST_CFG_KEY_NEVER_SET *";"no default and unset anywhere -> error"]};

.qt.qdata.testDatabentoFileBuildsExpectedPath:{[t]
    setenv[`DATABENTO_DATA_DIR;"/tmp/databento"];
    f:.qdata.databentoFile[`aapl;2026.02.25];
    setenv[`DATABENTO_DATA_DIR;""];
    .qunit.assertEquals[f;`$":/tmp/databento/AAPL/AAPL_2026-02-25_raw_mbp-10_us_hours.parquet";"lowercase symbol uppercased, date dashed"]};

/ #3266: uqs's parse_dotenv ends an unquoted value at whitespace then `#`;
/ this ended it only at a space, so a tab-# comment was read into the value.
.qt.qdata.testParseEnvEndsAValueAtATabComment:{[t]
    f:hsym `$"/tmp/uqf_test_data_parseenv4_",string[.z.i],".env";
    f 0: ("TABBED=/data/x\t# local copy";"SPACED=/y # note";"HASH=a#b";"LEAD=#c");
    d:.qdata.parseEnv[f];
    hdel f;
    .qunit.assertEquals[d`TABBED;"/data/x";"a tab before # starts a comment"];
    .qunit.assertEquals[d`SPACED;"/y";"as a space does"];
    .qunit.assertEquals[d`HASH;"a#b";"a # inside a word is the value's"];
    .qunit.assertEquals[d`LEAD;"#c";"and so is one that opens it"]};

/ #3401 QUANT3-10: uqs splits a value before stripping it (#3244), so
/ `A= # note` is empty and text glued to a closing quote is kept; q stripped
/ first and read "# note" and "\"x\"#c".
.qt.qdata.testParseEnvSplitsBeforeStrippingAsUqsDoes:{[t]
    f:hsym `$"/tmp/uqf_test_data_parseenv5_",string[.z.i],".env";
    f 0: ("A= # note";"C=\"x\"#c";"D='y'z # c";"B=plain # c");
    d:.qdata.parseEnv[f];
    hdel f;
    .qunit.assertEquals[d`A;"";"a value that is only a comment is empty"];
    .qunit.assertEquals[d`C;"x#c";"text glued to the closing quote is part of the value"];
    .qunit.assertEquals[d`D;"yz";"a glued tail before a comment"];
    .qunit.assertEquals[d`B;"plain";"an unquoted value still ends at its comment"]};


/ #3519: uqs's parse_dotenv drops a UTF-8 BOM (#3398); the first key must read here too.
.qt.qdata.testParseEnvDropsAByteOrderMark:{[t]
    f:hsym `$"/tmp/uqf_test_data_parseenv_bom_",string[.z.i],".env";
    f 0: enlist["\357\273\277DATABENTO_DATA_DIR=/data/db"],enlist "OTHER=1";
    d:.qdata.parseEnv[f];
    hdel f;
    .qunit.assertEquals[d`DATABENTO_DATA_DIR;"/data/db";"the first variable survives the BOM"];
    .qunit.assertEquals[d`OTHER;enlist "1";"and the rest"]};

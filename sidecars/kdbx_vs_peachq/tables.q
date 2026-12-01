/ q_benchmark_backfill1's target: one benchmark case measured on one interpreter, in one run.
q_benchmark:([]time:`timestamp$(); run_id:`guid$(); interpreter:`symbol$(); kind:`symbol$(); version:`symbol$(); case_name:`symbol$(); case_group:`symbol$(); size:`long$(); reps:`long$(); median_ns:`long$(); p10_ns:`long$(); p90_ns:`long$(); min_ns:`long$(); rows_per_sec:`float$(); mem_bytes:`long$(); result_hash:(); status:`symbol$(); error:())
nested[`q_benchmark;`result_hash`error!"CC"];

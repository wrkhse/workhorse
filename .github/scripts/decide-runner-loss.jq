# decide-runner-loss.jq
#
# Owner decision for the single REQUIRED check "review-fixtures (macos-latest)".
# Input: a slurped array of jobs pages, plus --arg run_conclusion, the
# workflow_run event's conclusion.
#
# A runner loss cancels only the job, so the run itself concludes failure (the
# incident run 46421892296 is exactly that). A run that concluded cancelled is
# a superseded push or a hand cancellation at whatever attempt, and that is
# never a lost runner, so it is never retried and never reported as one.
#
# Retry ONLY a verified zero-step, runner-less cancellation, once, on attempt 1
# of a run that concluded failure. Attempt >= 2 of a failed run is "fail": the
# one retry is spent and the required check must stay unsatisfied with the
# infrastructure cause named. Real results (pass, fail, or a cancellation after
# steps ran) are never retried. No branch emits a skip: no skip can satisfy the
# required context.

[ .[] | .jobs[] ] as $jobs
| ([$jobs[] | select(.name == "review-fixtures (macos-latest)")]) as $matches
| if ($matches | length) == 0 then
    { decision: "error", job_id: null, attempt: null,
      why: "required fixtures job review-fixtures (macos-latest) not found in run" }
  else
    # A list can hold more than one attempt of the same job. The newest attempt
    # decides, whatever order the pages arrive in, so the bound cannot fall
    # back to attempt 1 and rerun a second time.
    ($matches | max_by(.run_attempt)) as $job
    | ($job.run_attempt // 0) as $attempt
    | (($job.steps // []) | length) as $steps
    | (($job.conclusion // "unknown")) as $result
    | (($job.status == "completed") and
       ($result == "cancelled") and
       (($job.runner_id // 0) == 0) and
       ($steps == 0)) as $loss
    | if $loss and $run_conclusion == "failure" and $attempt == 1 then
        { decision: "retry", job_id: $job.id, attempt: $attempt,
          why: "verified zero-step runner-less cancellation on attempt 1" }
      elif $loss and $run_conclusion == "failure" then
        { decision: "fail", job_id: $job.id, attempt: $attempt,
          why: "verified zero-step runner-less cancellation persisted on attempt \($attempt); no further retry" }
      elif $loss then
        { decision: "none", job_id: $job.id, attempt: $attempt,
          why: "the run concluded \($run_conclusion) at attempt \($attempt); a superseded or cancelled run is not a lost runner" }
      else
        { decision: "none", job_id: $job.id, attempt: $attempt,
          why: "job produced a real result (\($result)), no retry" }
      end
  end

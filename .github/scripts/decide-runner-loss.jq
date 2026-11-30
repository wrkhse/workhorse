# decide-runner-loss.jq
#
# Owner decision for the single REQUIRED check "review-fixtures (macos-latest)".
# Input: a slurped array of jobs pages, plus --arg run_conclusion, the
# workflow_run event's conclusion.
#
# Retry ONLY a verified zero-step, runner-less cancellation, once, on attempt 1
# of a run that concluded failure. GitHub cancels a run's queued jobs when a
# newer push supersedes it, and those jobs carry the same empty signature; a
# superseded push is not a lost runner, so it is never retried.
#
# Attempt >= 2 is "fail" whatever the run concluded: the one retry is spent and
# the required check must stay unsatisfied with the infrastructure cause named.
# Real results (pass, fail, or a cancellation after steps ran) are never
# retried. No branch emits a skip: no skip can satisfy the required context.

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
    | if $loss and $attempt >= 2 then
        { decision: "fail", job_id: $job.id, attempt: $attempt,
          why: "verified zero-step runner-less cancellation persisted on attempt \($attempt); no further retry" }
      elif $loss and $attempt == 1 and $run_conclusion == "failure" then
        { decision: "retry", job_id: $job.id, attempt: $attempt,
          why: "verified zero-step runner-less cancellation on attempt 1" }
      elif $loss then
        { decision: "none", job_id: $job.id, attempt: $attempt,
          why: "the run concluded \($run_conclusion); a superseded run cancellation is not a lost runner" }
      else
        { decision: "none", job_id: $job.id, attempt: $attempt,
          why: "job produced a real result (\($result)), no retry" }
      end
  end

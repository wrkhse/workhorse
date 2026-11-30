# decide-runner-loss.jq
#
# Owner decision for the single REQUIRED check "review-fixtures (macos-latest)".
# Input: a slurped array of jobs pages, plus --arg run_conclusion, the
# workflow_run event's conclusion.
#
# Retry ONLY a verified zero-step, runner-less cancellation, once, on attempt 1.
# The run itself must have concluded "failure": GitHub cancels a run's queued
# jobs when a newer push supersedes it, and those jobs carry the same empty
# signature. A superseded push is not a lost runner.
#
# Attempt >= 2 is "fail": the required check stays unsatisfied and the wrapper
# reports the infrastructure cause. Real results (pass, fail, or a cancellation
# after steps ran) are never retried. No branch emits a skip: no skip can
# satisfy the required context.

[ .[] | .jobs[] ] as $jobs
| ([$jobs[] | select(.name == "review-fixtures (macos-latest)")]) as $matches
| if $run_conclusion != "failure" then
    { decision: "none", job_id: null, attempt: null,
      why: "the run concluded \($run_conclusion); only a failed run can carry a runner-loss retry" }
  elif ($matches | length) == 0 then
    { decision: "error", job_id: null, attempt: null,
      why: "required fixtures job review-fixtures (macos-latest) not found in run" }
  else
    $matches[0] as $job
    | ($job.run_attempt // 0) as $attempt
    | (($job.steps // []) | length) as $steps
    | (($job.conclusion // "unknown")) as $result
    | (($job.status == "completed") and
       ($result == "cancelled") and
       (($job.runner_id // 0) == 0) and
       ($steps == 0)) as $loss
    | if $loss and $attempt == 1 then
        { decision: "retry", job_id: $job.id, attempt: $attempt,
          why: "verified zero-step runner-less cancellation on attempt 1" }
      elif $loss and $attempt >= 2 then
        { decision: "fail", job_id: $job.id, attempt: $attempt,
          why: "verified zero-step runner-less cancellation persisted on attempt \($attempt); no further retry" }
      else
        { decision: "none", job_id: $job.id, attempt: $attempt,
          why: "job produced a real result (\($result)), no retry" }
      end
  end

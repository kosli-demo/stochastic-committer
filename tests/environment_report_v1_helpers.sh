# Asserts on the version 1 environment report in ${stdoutF}.

assert_report_equals()
{
  # The expected report is read from stdin; key order does not matter.
  local -r expected="$(jq --sort-keys .)"
  local -r actual="$(jq --sort-keys . "${stdoutF}")"
  assertEquals "report:$(dump_sss)" "${expected}" "${actual}"
}

assert_running_images_equal()
{
  # Each argument is "<image ref> <digest>". They must be every image the
  # report says is running, one per instance, in any order.
  local -r expected="$(printf '%s\n' "$@" | sort)"
  local -r actual="$(running_images | sort)"
  assertEquals "running images:$(dump_sss)" "${expected}" "${actual}"
}

running_images()
{
  # An instance runs its own components if it has any, else its workload's.
  jq --raw-output '
    .claims[].workload
    | .components as $workload_components
    | .instances[]
    | (.components // $workload_components)[].artifact
    | "\(.name) \(.fingerprint)"
  ' "${stdoutF}"
}

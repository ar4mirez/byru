# `ENV` is the process's environment, not a copy: a child sees what was set
# and does not see what was deleted (#44).
ENV["ROSICLER_SIGNALS_ENV"] = "set"
print `sh -c 'echo "$ROSICLER_SIGNALS_ENV"'`
ENV.delete("ROSICLER_SIGNALS_ENV")
print `sh -c 'echo "[${ROSICLER_SIGNALS_ENV-unset}]"'`
ENV.update("ROSICLER_SIGNALS_A" => "a", "ROSICLER_SIGNALS_B" => "b")
system("sh", "-c", 'echo "$ROSICLER_SIGNALS_A$ROSICLER_SIGNALS_B"')
p ENV.slice("ROSICLER_SIGNALS_A", "ROSICLER_SIGNALS_B")

# `ENV` is the process's environment, not a copy: a child sees what was set
# and does not see what was deleted (#44).
ENV["BYRU_SIGNALS_ENV"] = "set"
print `sh -c 'echo "$BYRU_SIGNALS_ENV"'`
ENV.delete("BYRU_SIGNALS_ENV")
print `sh -c 'echo "[${BYRU_SIGNALS_ENV-unset}]"'`
ENV.update("BYRU_SIGNALS_A" => "a", "BYRU_SIGNALS_B" => "b")
system("sh", "-c", 'echo "$BYRU_SIGNALS_A$BYRU_SIGNALS_B"')
p ENV.slice("BYRU_SIGNALS_A", "BYRU_SIGNALS_B")

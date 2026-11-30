package inference

import "core:fmt"
import "core:sync"
import "core:time"
import "core:time/timezone"
import "../log"

summary_mutex : sync.Mutex

log_round_summary :: proc(instance_id : u64, instance_name : string, round : u64, report : ^Round_Report) {
	tokens := 0
	for &system_trace in report.systems {
		tokens += system_trace.total_tokens
	}

	hour := 0
	minute := 0
	second := 0
	date_time, ok := time.time_to_datetime(time.now())
	if ok {
		region, region_ok := timezone.region_load("local")
		if region_ok {
			local_time, local_ok := timezone.datetime_to_tz(date_time, region)
			if local_ok {
				date_time = local_time
			}
			timezone.region_destroy(region)
		}
		hour = int(date_time.hour)
		minute = int(date_time.minute)
		second = int(date_time.second)
	}

	status := "ok"
	if !report.ok {
		status = "failed"
	}

	text := fmt.aprintf(
		"[%02d:%02d:%02d] instance=%d name=%s round=%d status=%s elapsed=%.3f wait=%.3f tokens=%d\n",
		hour, minute, second, instance_id, instance_name, round, status,
		report.elapsed, report.wait_elapsed, tokens,
	)

	sync.mutex_lock(&summary_mutex)
	log.write_log(text)
	sync.mutex_unlock(&summary_mutex)

	delete(text)
}

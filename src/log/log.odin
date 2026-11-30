package log

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "core:time/timezone"

LOG_DIR :: "resource/app_logs"

log_file : ^os.File

init_log :: proc() -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	if log_file != nil {
		return true
	}
	if os.make_directory_all(LOG_DIR) != nil {
		return false
	}

	date_time, date_time_ok := time.time_to_datetime(time.now())
	if !date_time_ok {
		return false
	}

	year := date_time.year
	month := date_time.month
	day := date_time.day
	hour := date_time.hour
	minute := date_time.minute
	second := date_time.second

	region, region_ok := timezone.region_load("local")
	if region_ok {
		local_time, local_ok := timezone.datetime_to_tz(date_time, region)
		if local_ok {
			year = local_time.year
			month = local_time.month
			day = local_time.day
			hour = local_time.hour
			minute = local_time.minute
			second = local_time.second
		}
		timezone.region_destroy(region)
	}

	file_name := fmt.aprintf("%04d-%02d-%02d_%02d-%02d-%02d-log.txt",
		year, month, day, hour, minute, second, allocator = context.temp_allocator)
	path := strings.concatenate({LOG_DIR, "/", file_name}, context.temp_allocator)

	file, open_error := os.open(path, {.Write, .Create, .Trunc})
	if open_error != nil {
		return false
	}

	log_file = file
	os.write_string(log_file, "Hello, Soilder!\n")
	return true
}

deinit_log :: proc() {
	if log_file == nil {
		return
	}
	os.close(log_file)
	log_file = nil
}

write_log :: proc(text : string) {
	if log_file == nil {
		return
	}
	os.write_string(log_file, text)
}

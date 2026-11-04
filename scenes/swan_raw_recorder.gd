extends RefCounted
## A bounded producer queue; all JSON encoding and file I/O run on a worker.
## On-device app-private storage only. No audio, images, sockets, or upload.
const DURATION_MS := 60000
const MAX_QUEUE := 180
var path := ""
var error := ""
var dropped := 0
var samples := 0
var active := false
var _thread: Thread
var _mutex := Mutex.new()
var _wake := Semaphore.new()
var _queue: Array = []
var _stop := false
var _start_ms := 0
var _next_ms := 0
var completed := false

func start(at_ms: int) -> void:
	# A second request cannot stall rendering while a previous writer flushes.
	if _thread != null and _thread.is_alive():
		return
	finish()
	path = "user://swan-tracking-%s-%s.jsonl" % [Time.get_datetime_string_from_system().replace(":", "-"), at_ms]
	error = ""
	dropped = 0
	samples = 0
	completed = false
	_stop = false
	_start_ms = at_ms
	_next_ms = at_ms
	active = true
	_thread = Thread.new()
	var code := _thread.start(_write_loop)
	if code != OK:
		error = "thread start %s" % code
		active = false

func capture(frame: Dictionary, at_ms: int) -> void:
	if not active:
		return
	if at_ms - _start_ms >= DURATION_MS:
		active = false
		_mutex.lock()
		_stop = true
		_mutex.unlock()
		_wake.post()
		return
	if at_ms < _next_ms:
		return
	_next_ms = at_ms + 34 # At most 30 Hz; bounded cost independent of display refresh.
	var row := frame.duplicate(true)
	row["elapsed_ms"] = at_ms - _start_ms
	_mutex.lock()
	if _queue.size() < MAX_QUEUE:
		_queue.append(row)
		samples += 1
	else:
		dropped += 1
	_mutex.unlock()
	_wake.post()

func _write_loop() -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		error = "file open %s" % FileAccess.get_open_error()
		return
	file.store_line(JSON.stringify({"schema": 1, "duration_ms": DURATION_MS, "privacy": "local raw tracker values; no audio/video", "eye_timestamp_limit": "PICO openness query has no hardware timestamp"}))
	while true:
		_wake.wait()
		_mutex.lock()
		var batch := _queue
		_queue = []
		var stopping := _stop
		_mutex.unlock()
		for row in batch:
			file.store_line(JSON.stringify(row))
		if file.get_error() != OK:
			error = "write %s" % file.get_error()
			break
		if stopping:
			file.store_line(JSON.stringify({"end": true, "samples": samples, "dropped": dropped}))
			break
	file.flush()
	file.close()
	_mutex.lock()
	completed = true
	_mutex.unlock()

func finish() -> void:
	active = false
	if _thread != null and _thread.is_started():
		_mutex.lock()
		_stop = true
		_mutex.unlock()
		_wake.post()
		_thread.wait_to_finish()
	_thread = null

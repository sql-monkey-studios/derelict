class_name InstanceLink
extends RefCounted
## A raid instance's end of the director link (#800, plan 81 L6/L7): connect and retry, the hello, the message sequence
## numbers, the orphan age and the save gate that follows from it. It reads only `clock` (monotonic seconds), never the
## wall clock. Call tick() each frame; gate_open() is also safe to call at any moment.
##
## Orphan age: now minus the time this end SENT the newest hello or status whose seq a welcome or ping has echoed
## (before the first echo, since it was made). The director cannot have read a message before it was sent, so this is
## never less than the time since the director last heard from the instance.

const LINK_TIMEOUT := InstanceDirector.LINK_TIMEOUT
const RETRY_SEC := 2.0
const WELCOME_TIMEOUT := 5.0
## Unechoed send times kept; an older echo than this says nothing useful.
const MAX_UNECHOED := 256

enum State { DOWN, CONNECTING, WAITING, LINKED }

## A message from the director other than welcome and ping.
signal message(msg: Dictionary)

var clock := func() -> float: return Time.get_ticks_msec() / 1000.0
## The hello's fields (without type, seq, secret and version), asked on every attempt.
var hello := Callable()
## Called once, the moment the orphan age reaches orphan_sec.
var on_latch := Callable()
var orphan_sec: float
var state := State.DOWN
var latched := false
var echoed_at := 0.0
var _port: int
var _secret: String
var _channel: DirectorLink.Channel
var _open := false # the gate: a fresh welcome read, and no loss declared since
var _seq := 0
var _sent := {} # seq -> send time
var _echoed := 0
var _deadline := 0.0
var _retry_at := 0.0
var _was_linked := false


func _init(port: int, secret: String, p_orphan_sec: float) -> void:
	_port = port
	_secret = secret
	orphan_sec = p_orphan_sec
	echoed_at = now()


func now() -> float:
	return clock.call()


func orphan_age() -> float:
	return now() - echoed_at


## Linked and heard from: what a first join needs.
func up() -> bool:
	return gate_open() and state == State.LINKED


## Whether a profile may be written: open while linked, shut from a declared loss until a fresh welcome, shut for good
## once the orphan age reaches orphan_sec. It checks the age itself, so a process that stalled is refused at its very
## first save.
func gate_open() -> bool:
	if not _check_orphan():
		return false
	if state == State.LINKED and orphan_age() >= LINK_TIMEOUT:
		_lose()
	return _open


func tick() -> void:
	if not _check_orphan():
		return
	match state:
		State.DOWN:
			if now() >= _retry_at:
				_connect()
		State.CONNECTING:
			_channel.tcp.poll()
			var status := _channel.tcp.get_status()
			if status == StreamPeerTCP.STATUS_CONNECTED:
				_channel.tcp.set_no_delay(true)
				_send_hello()
			elif status != StreamPeerTCP.STATUS_CONNECTING or now() >= _deadline:
				_fail()
		State.WAITING, State.LINKED:
			_read()
	_check_orphan()


## A message for the director. From the hello on it goes in order, without waiting for the welcome; with no link it is
## dropped (the next hello carries the state it led to).
func send(msg: Dictionary) -> void:
	if state == State.WAITING or state == State.LINKED:
		_channel.write(msg)


## A status, numbered so that the director's ping can echo it.
func send_status(fields: Dictionary) -> void:
	if state != State.WAITING and state != State.LINKED:
		return
	var msg := fields.duplicate()
	msg["type"] = "status"
	msg["seq"] = _number()
	_channel.write(msg)


func close() -> void:
	_open = false
	_fail()


func _number() -> int:
	_seq += 1
	_sent[_seq] = now()
	_sent.erase(_seq - MAX_UNECHOED)
	return _seq


func _connect() -> void:
	var tcp := StreamPeerTCP.new()
	_channel = DirectorLink.Channel.new(tcp)
	_deadline = now() + WELCOME_TIMEOUT
	_retry_at = now() + RETRY_SEC
	if tcp.connect_to_host("127.0.0.1", _port) != OK:
		_fail()
		return
	state = State.CONNECTING


func _send_hello() -> void:
	var msg: Dictionary = hello.call() if hello.is_valid() else {}
	msg["type"] = "hello"
	msg["seq"] = _number()
	msg["secret"] = _secret
	msg["version"] = DirectorLink.VERSION
	_channel.write(msg)
	state = State.WAITING
	_deadline = now() + WELCOME_TIMEOUT


func _read() -> void:
	var channel := _channel
	for msg in channel.read(DirectorLink.MAX_MESSAGE):
		if _channel != channel:
			return
		var type: String = msg["type"]
		if type == "welcome" or type == "ping":
			_echo(msg.get("seq"))
		if state == State.WAITING:
			if type != "welcome" or orphan_age() >= LINK_TIMEOUT:
				_fail() # a stale welcome is a failed attempt
				return
			state = State.LINKED
			_open = true
			print("NET: director link %s" % ("re-linked" if _was_linked else "up"))
			_was_linked = true
		elif type != "welcome" and type != "ping":
			message.emit(msg)
	if _channel != channel:
		return
	if state == State.LINKED and (channel.closed or orphan_age() >= LINK_TIMEOUT):
		_lose()
	elif state == State.WAITING and (channel.closed or now() >= _deadline):
		_fail()


func _echo(seq: Variant) -> void:
	if not (seq is float or seq is int):
		return
	var n := int(seq)
	if n <= _echoed or not _sent.has(n):
		return
	echoed_at = _sent[n]
	_echoed = n
	for old: int in _sent.keys():
		if old <= n:
			_sent.erase(old)


func _lose() -> void:
	print("NET: director link lost")
	_open = false
	_fail()
	_retry_at = now() + RETRY_SEC


## A failed attempt or a lost link: close, and try again at _retry_at.
func _fail() -> void:
	if _channel != null:
		_channel.close()
		_channel = null
	state = State.DOWN


func _check_orphan() -> bool:
	if not latched and orphan_age() >= orphan_sec:
		latched = true
		close()
		if on_latch.is_valid():
			on_latch.call()
	return not latched

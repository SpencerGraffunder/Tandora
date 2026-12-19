extends Node

const GameLogicScript = preload("res://scripts/GameLogic.gd")
const Enums = preload("res://scripts/Enums.gd")
const PlayerColorsScript = preload("res://scripts/PlayerColors.gd")
const ROOM_TIMEOUT = 900  # 15 minutes in seconds
const CHARS = "0123456789abcdefghijklmnopqrstuvwxyz"
const FULL_SYNC_HEADER: int = 0x00
const DELTA_HEADER: int = 0x01

var rooms: Dictionary = {}  # code -> Room
var peer_to_room: Dictionary = {}  # peer_id -> room_code

class Room:
	var code: String
	var peers: Array = []  # peer ids
	var local_player_counts: Dictionary = {}  # peer_id -> number of local players on that connection
	var peer_usernames: Dictionary = {}  # peer_id -> display name (used when leadership transfers)
	var username: String = ""  # display name of the host (used for leaderboards)
	var logic: Object = null
	var started: bool = false
	var creator: int = 0
	var starting_level: int = 0
	var starting_player_count: int = 0
	var idle_timer: float = 0.0
	var last_sent_board: Array = []   # flat copy of board after last send
	var last_sent_seq: int = 0        # sequence number of last sent delta packet
	var has_sent_initial_snapshot: bool = false
	# Colour each player slot is drawn with (see scripts/PlayerColors.gd).
	# Authoritative for the room: the lobby chips, the board and the previews all
	# get it from here, and it defaults to the historic player_number mapping.
	var player_colors: Array = []

	func _init(p_code: String, p_creator: int):
		code = p_code
		creator = p_creator
		peers.append(p_creator)

	# Total number of player slots the room occupies (sum of each peer's local players).
	func total_players() -> int:
		var total: int = 0
		for peer_id in peers:
			total += local_player_counts.get(peer_id, 1)
		return total

	# First (lowest) player number owned by the peer at peers[peer_index].
	func first_player_number(peer_index: int) -> int:
		var first: int = 0
		for i in range(peer_index):
			first += local_player_counts.get(peers[i], 1)
		return first

	# Number of player slots this peer owns (its chips are the only ones it may
	# recolour).
	func local_count_of(peer_id: int) -> int:
		return local_player_counts.get(peer_id, 1)

	# Grow the palette to one entry per room slot, filling gaps with each slot's
	# default colour. Called whenever the slot count changes so nobody inherits
	# another player's colour by accident.
	func ensure_colors() -> void:
		var needed: int = max(PlayerColorsScript.SLOTS, total_players())
		for i in range(needed):
			if i >= player_colors.size():
				player_colors.append(PlayerColorsScript.default_for(i))
			elif not PlayerColorsScript.is_valid(int(player_colors[i])):
				player_colors[i] = PlayerColorsScript.default_for(i)

	# Where each peer's seats sit right now (first slot + how many), so a later
	# rebuild can find a peer's colours again after the seats have shifted.
	func seat_map() -> Dictionary:
		var out: Dictionary = {}
		for peer_id in peers:
			out[peer_id] = {
				"first": first_player_number(peers.find(peer_id)),
				"count": local_count_of(peer_id),
			}
		return out

	# Rebuild the palette in the CURRENT seat order from the positions recorded
	# in `old_seats`. Seats shift when a peer leaves or changes how many local
	# players it has; without this a player's chosen colour would silently end up
	# on somebody else — or on a seat that only just appeared. A peer's seats
	# beyond its OLD count have no colour to inherit, and peers that are gone are
	# not carried at all, which is what puts their colour back in the pool.
	func reseat_colors(old_seats: Dictionary) -> void:
		var rebuilt: Array = []
		for peer_id in peers:
			var seats: Dictionary = old_seats.get(peer_id, {})
			var from: int = int(seats.get("first", 0))
			var old_count: int = int(seats.get("count", 0))
			for k in range(local_count_of(peer_id)):
				var src: int = from + k
				if k < old_count and src < player_colors.size():
					rebuilt.append(player_colors[src])
				else:
					rebuilt.append(PlayerColorsScript.default_for(rebuilt.size()))
		player_colors = rebuilt
		ensure_colors()

	func player_owns_slot(peer_id: int, player_number: int) -> bool:
		if not peers.has(peer_id):
			return false
		var first: int = first_player_number(peers.find(peer_id))
		return player_number >= first and player_number < first + local_count_of(peer_id)

func generate_code() -> String:
	var code_length = 3
	if OS.has_feature("local"):
		code_length = 1
	while true:
		var code = ""
		for i in range(code_length):
			code += String.chr(randi() % 26 + 97)
		if not rooms.has(code):
			return code
	return ""

func create_room(creator_id: int, starting_level: int, local_count: int = 1, username: String = "") -> String:
	var code = generate_code()
	var room = Room.new(code, creator_id)
	room.starting_level = starting_level
	room.local_player_counts[creator_id] = clampi(local_count, 1, 4)
	room.peer_usernames[creator_id] = username
	room.username = username
	room.ensure_colors()
	rooms[code] = room
	peer_to_room[creator_id] = code
	print_verbose("[SERVER RoomManager] create_room: Room created: ", code, " by peer ", creator_id, " at level ", starting_level, " with ", room.local_player_counts[creator_id], " local players")
	return code

func join_room(peer_id: int, code: String, local_count: int = 1, username: String = "") -> bool:
	code = code.to_lower()
	if not rooms.has(code):
		print_verbose("[SERVER RoomManager] join_room: Room ", code, " not found")
		return false
	var room = rooms[code]
	if room.started:
		print_verbose("[SERVER RoomManager] join_room: Room ", code, " already started")
		return false
	local_count = clampi(local_count, 1, 4)
	if room.total_players() + local_count > 8:
		print_verbose("[SERVER RoomManager] join_room: Room ", code, " is full (slots)")
		return false
	if not room.peers.has(peer_id):
		room.peers.append(peer_id)
	peer_to_room[peer_id] = code
	room.local_player_counts[peer_id] = local_count
	room.peer_usernames[peer_id] = username
	# A new slot list means new default colours for the added slots.
	room.ensure_colors()
	print_verbose("[SERVER RoomManager] join_room: Peer ", peer_id, " joined room ", code, " (now ", room.total_players(), " player slots)")
	return true

# Updates how many local players a peer contributes to a room. Clamps so the
# room never exceeds the 8-slot cap. Returns the new total player count, or -1
# if the peer isn't in a room.
func update_local_players(peer_id: int, count: int) -> int:
	if not peer_to_room.has(peer_id):
		return -1
	var room = rooms[peer_to_room[peer_id]]
	if room.started:
		return room.total_players()
	var current: int = room.local_player_counts.get(peer_id, 1)
	var others: int = room.total_players() - current
	var clamped: int = clampi(count, 1, max(1, 8 - others))
	# Same reason as in leave_room: changing the seat count shifts every slot
	# after it, so carry the colours through the shift instead of leaving them
	# behind. Slots this peer gave up fall back to their defaults.
	var old_seats: Dictionary = room.seat_map()
	room.local_player_counts[peer_id] = clamped
	room.reseat_colors(old_seats)
	print_verbose("[SERVER RoomManager] update_local_players: Peer ", peer_id, " now has ", clamped, " local players (total ", room.total_players(), ")")
	return room.total_players()

# Server-side "tap your colour chip": move one of a peer's OWN player slots to
# another colour. Rules enforced here (never on the client) so a room stays
# consistent and a peer cannot recolour someone else:
#   * only while the room is still in the lobby
#   * only for slots that belong to the requesting peer
#   * only a real colour (0..COUNT-1)
#   * single player is exempt: colour follows the piece type there, so tapping
#     would change nothing visible and is ignored
# If another slot already wears that colour the two swap, which keeps the room
# collision-free instead of refusing the tap.
func set_player_color(peer_id: int, player_number: int, color: int) -> bool:
	var room = get_room_for_peer(peer_id)
	if room == null:
		return false
	room.ensure_colors()
	if room.started or room.total_players() <= 1:
		return false
	if not room.player_owns_slot(peer_id, player_number):
		return false
	if not PlayerColorsScript.is_valid(color):
		return false
	var previous: int = int(room.player_colors[player_number])
	if previous == color:
		return false
	var other: int = room.player_colors.find(color)
	if other >= 0:
		room.player_colors[other] = previous  # swap, stay collision-free
	room.player_colors[player_number] = color
	# One message carrying the whole palette, tagged with the slot that was
	# tapped: a swap touches two slots and every client must end up identical.
	for peer in room.peers:
		Network.rpc_player_colors.rpc_id(peer, room.player_colors.duplicate(), player_number)
	print_verbose("[SERVER RoomManager] set_player_color: slot ", player_number,
		" -> colour ", color, " in room ", room.code)
	return true

func reassign_peer(code: String, old_peer_id: int, new_peer_id: int) -> void:
	if not rooms.has(code):
		print_verbose("[SERVER RoomManager] reassign_peer: Room ", code, " not found")
		return
	var room = rooms[code]
	if old_peer_id == new_peer_id:
		print_verbose("[SERVER RoomManager] reassign_peer: old_peer_id and new_peer_id are the same (", old_peer_id, ")")
		return
	if not room.peers.has(old_peer_id):
		print_verbose("[SERVER RoomManager] reassign_peer: old_peer_id ", old_peer_id, " not in room ", code)
		return
	room.peers.erase(old_peer_id)
	if not room.peers.has(new_peer_id):
		room.peers.append(new_peer_id)
	peer_to_room.erase(old_peer_id)
	peer_to_room[new_peer_id] = code
	# Carry over the local player count and username from the old connection.
	if room.local_player_counts.has(old_peer_id):
		room.local_player_counts[new_peer_id] = room.local_player_counts[old_peer_id]
		room.local_player_counts.erase(old_peer_id)
	if room.peer_usernames.has(old_peer_id):
		room.peer_usernames[new_peer_id] = room.peer_usernames[old_peer_id]
		room.peer_usernames.erase(old_peer_id)
	print_verbose("[SERVER RoomManager] reassign_peer: Reassigned ", old_peer_id, " to ", new_peer_id, " in room ", code)

func leave_room(peer_id: int) -> void:
	print_verbose("[SERVER RoomManager] leave_room: Peer ", peer_id, " leaving")
	if not peer_to_room.has(peer_id):
		print_verbose("[SERVER RoomManager] leave_room: Peer not in any room")
		return
	var code = peer_to_room[peer_id]
	peer_to_room.erase(peer_id)
	if not rooms.has(code):
		print_verbose("[SERVER RoomManager] leave_room: Room ", code, " not found")
		return
	var room = rooms[code]
	# Seats shift when a peer goes away, so remember where everybody's colours
	# are first and rebuild the palette around the departing player (their
	# colours come back into the pool for whoever takes the seat).
	var old_seats: Dictionary = room.seat_map()
	room.peers.erase(peer_id)
	room.local_player_counts.erase(peer_id)
	room.peer_usernames.erase(peer_id)
	room.reseat_colors(old_seats)
	print_verbose("[SERVER RoomManager] leave_room: Room ", code, " now has ", room.peers.size(), " peers / ", room.total_players(), " slots")
	if room.peers.is_empty():
		print_verbose("[SERVER RoomManager] leave_room: Room is now empty, dissolving")
		dissolve_room(code)
	else:
		# If the creator left, hand leadership to the oldest remaining peer and
		# adopt their username for the leaderboard.
		if not room.peers.has(room.creator):
			room.creator = room.peers[0]
			room.username = room.peer_usernames.get(room.creator, "")
			print_verbose("[SERVER RoomManager] leave_room: New creator for room ", code, " is ", room.creator, " username=", room.username)
		print_verbose("[SERVER RoomManager] leave_room: Room still has players, keeping it alive")

func dissolve_room(code: String) -> void:
	if not rooms.has(code):
		print_verbose("[SERVER RoomManager] dissolve_room: Room ", code, " not found")
		return
	var room = rooms[code]
	print_verbose("[SERVER RoomManager] dissolve_room: Dissolving room ", code, " with peers: ", room.peers)
	for peer_id in room.peers:
		peer_to_room.erase(peer_id)
	rooms.erase(code)
	print_verbose("[SERVER RoomManager] dissolve_room: Room ", code, " dissolved")

func start_room(code: String) -> bool:
	if not rooms.has(code):
		return false
	var room = rooms[code]
	if room.started:
		return false
	var total_players = room.total_players()
	room.ensure_colors()
	room.logic = GameLogicScript.new()
	room.logic.reset(total_players, room.starting_level)
	room.starting_player_count = total_players
	room.logic.game_over_triggered.connect(func(): _on_game_over(code))
	room.started = true
	# Initialize last_sent_board to all BLANK so first tick diffs as fully changed
	var board_width = (4 * total_players) + 6
	room.last_sent_board = []
	for r in range(Enums.TOTAL_ROWS):
		var row = []
		for c in range(board_width):
			row.append(Enums.TileType.BLANK)
		room.last_sent_board.append(row)
	room.last_sent_seq = 0
	print_verbose("Room started: ", code, " with ", room.peers.size(), " peers / ", total_players, " players")
	return true

func get_room_for_peer(peer_id: int) -> Room:
	if not peer_to_room.has(peer_id):
		print_verbose("[SERVER RoomManager] get_room_for_peer: peer_id ", peer_id, " not in peer_to_room. peer_to_room=", peer_to_room)
		return null
	var code = peer_to_room[peer_id]
	if not rooms.has(code):
		print_verbose("[SERVER RoomManager] get_room_for_peer: code ", code, " not in rooms. rooms=", rooms.keys())
		return null
	return rooms[code]

func tick(delta: float) -> void:
	for code in rooms.keys():
		var room = rooms[code]
		if room.started and room.logic != null:
			room.logic.tick()
			_sync_room_state(code)
		else:
			room.idle_timer += delta
			if room.idle_timer >= ROOM_TIMEOUT:
				print_verbose("Room timed out: ", code)
				dissolve_room(code)

func _sync_room_state(code: String) -> void:
	if not rooms.has(code):
		return
	var room = rooms[code]
	var board = room.logic.state.board
	
	if not room.has_sent_initial_snapshot:
		var players_data_compat = _serialize_players(room)
		var score_data_compat = {
			"score": room.logic.state.score,
			"level": room.logic.state.current_level,
			"lines_cleared": room.logic.lines_cleared
		}
		var packet_compat = _serialize_full_snapshot(room, players_data_compat, score_data_compat)
		# Update last_sent_board
		for r in range(board.size()):
			for c in range(board[r].size()):
				room.last_sent_board[r][c] = board[r][c]
		for peer_id in room.peers:
			Network.rpc_sync_state.rpc_id(peer_id, packet_compat)
		room.has_sent_initial_snapshot = true
		return

	# Build changed cells list by diffing against last_sent_board
	var changed_cells: Array = []  # each entry: [row, col, value]
	for r in range(board.size()):
		for c in range(board[r].size()):
			var current_val = board[r][c]
			var last_val = room.last_sent_board[r][c] if room.last_sent_board.size() > r else Enums.TileType.BLANK
			if current_val != last_val:
				changed_cells.append([r, c, current_val])

	# Serialize player piece state (always included, small)
	var players_data = _serialize_players(room)

	# Serialize score data
	var score_data = {
		"score": room.logic.state.score,
		"level": room.logic.state.current_level,
		"lines_cleared": room.logic.lines_cleared
	}

	var packet: PackedByteArray
	var full_cell_count = board.size() * board[0].size()

	if changed_cells.size() >= full_cell_count:
		# Delta is at least as big as full board — send full snapshot
		packet = _serialize_full_snapshot(room, players_data, score_data)
	else:
		room.last_sent_seq = (room.last_sent_seq + 1) & 0xFFFF
		packet = _serialize_delta(room, changed_cells, players_data, score_data)

	# Update last_sent_board to current state
	for r in range(board.size()):
		for c in range(board[r].size()):
			room.last_sent_board[r][c] = board[r][c]

	for peer_id in room.peers:
		Network.rpc_sync_state.rpc_id(peer_id, packet)

# Sends a full snapshot to a single peer (for resync requests)
func send_full_snapshot_to_peer(peer_id: int) -> void:
	var room = get_room_for_peer(peer_id)
	if room == null or not room.started:
		return
	var players_data = _serialize_players(room)
	var score_data = {
		"score": room.logic.state.score,
		"level": room.logic.state.current_level,
		"lines_cleared": room.logic.lines_cleared
	}
	var packet = _serialize_full_snapshot(room, players_data, score_data)
	Network.rpc_sync_state.rpc_id(peer_id, packet)

func _serialize_players(room) -> Array:
	var players_data = []
	for p in room.logic.state.players:
		var piece_locs = []
		var piece_type = -1
		var piece_player = -1
		if p.active_piece != null:
			for loc in p.active_piece.locations:
				piece_locs.append([loc.x, loc.y])
			piece_type = p.active_piece.piece_type
			piece_player = p.active_piece.player_number
		var next_locs = []
		var next_type = -1
		if p.next_piece != null:
			for loc in p.next_piece.locations:
				next_locs.append([loc.x, loc.y])
			next_type = p.next_piece.piece_type
		players_data.append({
			"player_number": p.player_number,
			"piece_locs": piece_locs,
			"piece_type": piece_type,
			"piece_player": piece_player,
			"next_locs": next_locs,
			"next_type": next_type
		})
	return players_data

# Packet format (full snapshot):
# [0x00]                    1 byte  header
# [score]                   4 bytes int32
# [level]                   2 bytes uint16
# [lines_cleared]           4 bytes int32
# [player_count]            1 byte
# [per player: see _write_player_to_buffer]
# [clearing_line_count]     1 byte
# [per line: board_index, counter]
# [game_over_progress]      1 byte (0..255, based on the existing die-counter delay)
# [cell_count]              2 bytes uint16 — number of non-BLANK cells
# [per cell: uint16]        2 bytes each, see _pack_cell
func _serialize_full_snapshot(room, players_data: Array, score_data: Dictionary) -> PackedByteArray:
	var buf := StreamPeerBuffer.new()
	buf.put_u8(FULL_SYNC_HEADER)
	buf.put_u32(score_data.score)
	buf.put_u16(score_data.level)
	buf.put_u32(score_data.lines_cleared)
	buf.put_u8(players_data.size())
	for pd in players_data:
		_write_player_to_buffer(buf, pd)
	_write_clearing_lines_to_buffer(buf, room)
	buf.put_u8(_encode_game_over_progress(room))

	# Write all non-BLANK cells
	var board = room.logic.state.board
	var non_blank: Array = []
	for r in range(board.size()):
		for c in range(board[r].size()):
			if board[r][c] != Enums.TileType.BLANK:
				non_blank.append([r, c, board[r][c]])
	buf.put_u16(non_blank.size())
	for cell in non_blank:
		buf.put_u16(_pack_cell(cell[0], cell[1], cell[2]))

	return buf.data_array

# Packet format (delta):
# [0x01]                    1 byte  header
# [seq]                     2 bytes uint16
# [score]                   4 bytes int32
# [level]                   2 bytes uint16
# [lines_cleared]           4 bytes int32
# [player_count]            1 byte
# [per player: see _write_player_to_buffer]
# [clearing_line_count]     1 byte
# [per line: board_index, counter]
# [game_over_progress]      1 byte (0..255, based on the existing die-counter delay)
# [cell_count]              2 bytes uint16 — number of changed cells
# [per cell: uint16]        2 bytes each, see _pack_cell
func _serialize_delta(room, changed_cells: Array, players_data: Array, score_data: Dictionary) -> PackedByteArray:
	var buf := StreamPeerBuffer.new()
	buf.put_u8(DELTA_HEADER)
	buf.put_u16(room.last_sent_seq)
	buf.put_u32(score_data.score)
	buf.put_u16(score_data.level)
	buf.put_u32(score_data.lines_cleared)
	buf.put_u8(players_data.size())
	for pd in players_data:
		_write_player_to_buffer(buf, pd)
	_write_clearing_lines_to_buffer(buf, room)
	buf.put_u8(_encode_game_over_progress(room))
	buf.put_u16(changed_cells.size())
	for cell in changed_cells:
		buf.put_u16(_pack_cell(cell[0], cell[1], cell[2]))
	return buf.data_array

# Per-player layout:
# [player_number]           1 byte
# [piece_type]              1 byte (255 = no piece)
# [piece_player]            1 byte (255 = no piece)
# [piece_loc_count]         1 byte
# [per loc: col, row]       2 bytes each (1 byte col, 1 byte row)
# [next_type]               1 byte (255 = no next)
# [next_loc_count]          1 byte
# [per loc: col, row]       2 bytes each
func _write_player_to_buffer(buf: StreamPeerBuffer, pd: Dictionary) -> void:
	buf.put_u8(pd.player_number)
	buf.put_u8(pd.piece_type if pd.piece_type != -1 else 255)
	buf.put_u8(pd.piece_player if pd.piece_player != -1 else 255)
	buf.put_u8(pd.piece_locs.size())
	for loc in pd.piece_locs:
		buf.put_u8(loc[0])  # col
		buf.put_u8(loc[1])  # row
	buf.put_u8(pd.next_type if pd.next_type != -1 else 255)
	buf.put_u8(pd.next_locs.size())
	for loc in pd.next_locs:
		buf.put_u8(loc[0])  # col
		buf.put_u8(loc[1])  # row

func _write_clearing_lines_to_buffer(buf: StreamPeerBuffer, room) -> void:
	var clearing_lines = room.logic.clearing_lines
	buf.put_u8(clearing_lines.size())
	for line in clearing_lines:
		buf.put_u8(line.board_index)
		buf.put_u8(line.counter)

func _encode_game_over_progress(room) -> int:
	if room.logic == null:
		return 0
	var ratio = clampf(float(room.logic.die_counter) / 120.0, 0.0, 1.0)
	if ratio >= 1.0:
		return 255
	return int(floor(ratio * 255.0))

# Cell packing: 16 bits
# [row: 5 bits][col: 6 bits][value+1: 4 bits][unused: 1 bit]
# value is stored as value+1 so BLANK(-1) becomes 0, types 0-8 become 1-9
func _pack_cell(row: int, col: int, value: int) -> int:
	var encoded_value = value + 1  # BLANK(-1)->0, types 0-8 -> 1-9
	return ((row & 0x1F) << 11) | ((col & 0x3F) << 5) | ((encoded_value & 0xF) << 1)

func _on_game_over(code: String) -> void:
	if not rooms.has(code):
		print_verbose("[SERVER RoomManager] _on_game_over: Room ", code, " not found")
		return
	var room = rooms[code]
	var player_numbers: Array = []
	for i in range(room.peers.size()):
		player_numbers.append(i)
	var timestamp = Time.get_datetime_string_from_system(false, false)
	Network.save_leaderboard_entry(room.starting_player_count, room.logic.state.score, room.logic.state.current_level, player_numbers, room.username, timestamp)
	print_verbose("[SERVER RoomManager] _on_game_over: Sending game over to ", room.peers.size(), " peers in room ", code)
	for peer_id in room.peers:
		print_verbose("[SERVER RoomManager] _on_game_over: Sending rpc_game_over to peer ", peer_id)
		Network.rpc_game_over.rpc_id(peer_id, room.logic.state.score, room.logic.state.current_level)
	dissolve_room(code)

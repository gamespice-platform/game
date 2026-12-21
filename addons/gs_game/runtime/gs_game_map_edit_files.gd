extends RefCounted

## The map editor's export files: one JSON file per map and object family under [constant DIR], which another game or server imports.

const DIR := "user://map_exports"


static func path_for(map_id: String, provider_id: String) -> String:
	return "%s/%s-%s.json" % [DIR, map_id.validate_filename(), provider_id.validate_filename()]


## Writes the file; "" or why not.
static func write(path: String, text: String) -> String:
	DirAccess.make_dir_recursive_absolute(DIR)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return "cannot write %s (%s)" % [path, error_string(FileAccess.get_open_error())]
	file.store_string(text)
	return "" if file.get_error() == OK else "cannot write %s" % path


static func read(path: String) -> String:
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else ""


## Paths of the exported files of one family, the running map's own first.
static func found(map_id: String, provider_id: String) -> PackedStringArray:
	var out := PackedStringArray()
	var own := path_for(map_id, provider_id)
	if FileAccess.file_exists(own):
		out.append(own)
	if not DirAccess.dir_exists_absolute(DIR):
		return out
	for file in DirAccess.get_files_at(DIR):
		var path := "%s/%s" % [DIR, file]
		if file.ends_with("-%s.json" % provider_id.validate_filename()) and path != own:
			out.append(path)
	return out

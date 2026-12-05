class_name UI
## Petits constructeurs d'interface partagés par les écrans (interface mobile, gros boutons).

const FONT_SIZE := 26
const TITLE_SIZE := 40
const BUTTON_HEIGHT := 72


## Racine standard d'un écran : marges, défilement vertical, colonne.
static func screen(parent: Control) -> VBoxContainer:
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side: String in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	parent.add_child(margin)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	margin.add_child(scroll)
	var column := VBoxContainer.new()
	column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_theme_constant_override("separation", 14)
	scroll.add_child(column)
	return column


static func label(text: String, size: int = FONT_SIZE) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", size)
	return l


static func title(text: String) -> Label:
	var l := label(text, TITLE_SIZE)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l


static func section(text: String) -> Label:
	var l := label(text, FONT_SIZE + 4)
	l.add_theme_color_override("font_color", Color(0.95, 0.78, 0.45))
	return l


static func button(text: String, on_pressed: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, BUTTON_HEIGHT)
	b.add_theme_font_size_override("font_size", FONT_SIZE)
	b.pressed.connect(on_pressed)
	return b


static func input(placeholder: String, secret: bool = false) -> LineEdit:
	var e := LineEdit.new()
	e.placeholder_text = placeholder
	e.secret = secret
	e.custom_minimum_size = Vector2(0, BUTTON_HEIGHT)
	e.add_theme_font_size_override("font_size", FONT_SIZE)
	return e


## Une ligne « [icône] texte ... bouton ».
static func row(text: String, button_text: String = "", on_pressed: Callable = Callable(),
		icon: Texture2D = null) -> HBoxContainer:
	var h := HBoxContainer.new()
	if icon != null:
		var pic := TextureRect.new()
		pic.texture = icon
		pic.custom_minimum_size = Vector2(56, 56)
		pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		h.add_child(pic)
	var l := label(text)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(l)
	if button_text != "":
		var b := button(button_text, on_pressed)
		b.custom_minimum_size = Vector2(160, BUTTON_HEIGHT)
		h.add_child(b)
	return h


static func clear(node: Node) -> void:
	for child in node.get_children():
		node.remove_child(child)
		child.queue_free()


## « minerai_rare » devient « minerai rare ».
static func nice(resource: String) -> String:
	return resource.replace("_", " ")


## Texture d'un asset généré (res://assets/generes/<dossier>/<nom>.png), ou null s'il n'existe pas.
static func asset(folder: String, asset_name: String) -> Texture2D:
	var path := "res://assets/generes/%s/%s.png" % [folder, asset_name]
	return load(path) if ResourceLoader.exists(path) else null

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


# --- Écrans à onglets -----------------------------------------------------------

const TAB_BAR_HEIGHT := 104
const CHIP_ICON := 40
## Couleur des messages de résultat (« Trouvé : fer »).
const MESSAGE_COLOR := Color(1, 0.85, 0.6)


## Écran à onglets : barre du haut (retour + titre), bandeau d'état, message,
## page défilante, barre d'onglets en bas. `tabs` : liste de [nom, icône ou null].
## Renvoie {title, header, message, pages, buttons, scroll}.
static func tabbed_screen(parent: Control, title_text: String, on_back: Callable, tabs: Array) -> Dictionary:
	var root := VBoxContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("separation", 0)
	parent.add_child(root)

	var top := MarginContainer.new()
	for side: String in ["left", "right", "top"]:
		top.add_theme_constant_override("margin_" + side, 16)
	root.add_child(top)
	var top_col := VBoxContainer.new()
	top.add_child(top_col)
	var bar := HBoxContainer.new()
	top_col.add_child(bar)
	var back := button("‹", on_back)
	back.custom_minimum_size = Vector2(72, 64)
	back.add_theme_font_size_override("font_size", 40)
	bar.add_child(back)
	var t := label(title_text, 30)
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	t.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	bar.add_child(t)
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(72, 0)
	bar.add_child(spacer)
	var header := HFlowContainer.new()
	header.add_theme_constant_override("h_separation", 18)
	header.alignment = FlowContainer.ALIGNMENT_CENTER
	top_col.add_child(header)
	var message := label("", 22)
	message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	message.add_theme_color_override("font_color", MESSAGE_COLOR)
	top_col.add_child(message)

	var body := MarginContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for side: String in ["left", "right", "top", "bottom"]:
		body.add_theme_constant_override("margin_" + side, 16)
	root.add_child(body)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body.add_child(scroll)
	var stack := VBoxContainer.new()
	stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(stack)

	var tab_bar := HBoxContainer.new()
	tab_bar.add_theme_constant_override("separation", 2)
	root.add_child(tab_bar)
	var pages: Array[VBoxContainer] = []
	var buttons: Array[Button] = []
	var screen := {"title": t, "header": header, "message": message, "pages": pages,
		"buttons": buttons, "scroll": scroll}
	for i in tabs.size():
		var page := VBoxContainer.new()
		page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		page.add_theme_constant_override("separation", 12)
		stack.add_child(page)
		pages.append(page)
		var b := Button.new()
		b.text = tabs[i][0]
		b.icon = tabs[i][1]
		b.expand_icon = true
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
		b.add_theme_constant_override("icon_max_width", 52)
		b.add_theme_font_size_override("font_size", 20)
		b.custom_minimum_size = Vector2(0, TAB_BAR_HEIGHT)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.toggle_mode = true
		b.pressed.connect(select_tab.bind(screen, i))
		tab_bar.add_child(b)
		buttons.append(b)
	select_tab(screen, 0)
	return screen


static func select_tab(screen: Dictionary, index: int) -> void:
	var pages: Array = screen["pages"]
	for i in pages.size():
		(pages[i] as Control).visible = i == index
		(screen["buttons"][i] as Button).button_pressed = i == index
	(screen["scroll"] as ScrollContainer).scroll_vertical = 0
	screen["current"] = index


## Petite pastille « [icône] texte » pour les bandeaux d'état.
static func chip(icon: Texture2D, text: String, color: Color = Color.WHITE) -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 4)
	if icon != null:
		h.add_child(picture(icon, CHIP_ICON))
	var l := label(text, 24)
	l.autowrap_mode = TextServer.AUTOWRAP_OFF
	l.add_theme_color_override("font_color", color)
	h.add_child(l)
	return h


static func picture(icon: Texture2D, side: int) -> TextureRect:
	var pic := TextureRect.new()
	pic.texture = icon
	pic.custom_minimum_size = Vector2(side, side)
	pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	return pic


## Rangée d'icônes avec quantités (coûts, ingrédients). Si `compare`, les quantités
## absentes de `have` ou insuffisantes sont en rouge.
static func costs(items: Dictionary, have: Dictionary = {}, compare: bool = false) -> HFlowContainer:
	var row := HFlowContainer.new()
	row.add_theme_constant_override("h_separation", 10)
	for k: String in items:
		var tex := asset("icones", k)
		var text := "%d" % int(items[k]) if tex != null else "%d %s" % [int(items[k]), nice(k)]
		var red := compare and int(have.get(k, 0)) < int(items[k])
		var c := chip(tex, text, Color(1, 0.55, 0.45) if red else Color.WHITE)
		c.tooltip_text = nice(k)
		(c.get_child(c.get_child_count() - 1) as Label).add_theme_font_size_override("font_size", 22)
		row.add_child(c)
	return row

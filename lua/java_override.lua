-- Replacement for nvim-jdtls' "Override/Implement Methods" prompt.
--
-- The stock prompt is a numbered text input. This one is a snacks picker:
--
--   * Entries are grouped by the class/interface that declares the method. A
--     "── Class ──" row is itself pickable and means "every method from it".
--   * Two shortcuts sit on top:
--       ★ Implement all required -> every abstract method you must implement
--       ★ Override all inherited -> every overridable method
--   * The preview pane shows the exact stub jdtls will generate.
--
-- Keys. No Alt (terminal/tmux eat it) and no Ctrl-a (tmux prefix).
--   In the search box (insert or normal mode):
--     <CR>   apply the highlighted entry, or everything you marked
--     <Tab>  mark / unmark the highlighted entry (snacks default)
--     <C-e>  mark every method currently shown (respects the search filter);
--            press again to clear
--     <C-y>  mark only the required methods currently shown
--     <C-x>  clear all marks
--   In the list (press <Esc> first, then):
--     a  mark all shown     r  mark required     x  clear marks
--
-- Wired in lua/plugins/java.lua through the client `commands` table, which the
-- jdtls code action "Override/Implement Methods..." invokes.

local M = {}

local function params_of(method)
	return table.concat(method.parameters or {}, ", ")
end

local function key_of(method)
	return method.bindingKey or (method.declaringClass .. "#" .. method.name .. "(" .. params_of(method) .. ")")
end

local function label(method)
	return string.format("  %s(%s)%s", method.name, params_of(method), method.unimplemented and "  [required]" or "")
end

--- Asks jdtls to generate the chosen methods and applies the resulting edit.
local function apply(client, ctx, methods)
	if #methods == 0 then
		vim.notify("No methods selected", vim.log.levels.INFO)
		return
	end
	local params = { context = ctx.params, overridableMethods = methods }
	client:request("java/addOverridableMethods", params, function(err, edit)
		if err then
			vim.notify("Error generating methods: " .. err.message, vim.log.levels.ERROR)
			return
		end
		if edit then
			vim.lsp.util.apply_workspace_edit(edit, client.offset_encoding or "utf-16")
		end
	end, ctx.bufnr)
end

--- Pulls the generated source out of a workspace edit, for the preview.
local function stub_text(edit)
	local parts = {}
	local function take(edits)
		for _, e in ipairs(edits or {}) do
			table.insert(parts, e.newText)
		end
	end
	for _, edits in pairs(edit.changes or {}) do
		take(edits)
	end
	for _, change in ipairs(edit.documentChanges or {}) do
		take(change.edits)
	end
	local text = table.concat(parts, "\n"):gsub("\r", "")
	text = text:gsub("^%s*\n", ""):gsub("%s+$", "")
	return text ~= "" and text or "-- nothing to generate"
end

--- Groups methods by declaring class. Classes with required methods come first;
--- otherwise jdtls' own order is kept.
local function group(methods)
	local order, by_class = {}, {}
	for _, m in ipairs(methods) do
		local c = m.declaringClass or "?"
		if not by_class[c] then
			by_class[c] = { name = c, methods = {}, required = 0 }
			table.insert(order, by_class[c])
		end
		table.insert(by_class[c].methods, m)
		if m.unimplemented then
			by_class[c].required = by_class[c].required + 1
		end
	end
	local indexed = {}
	for i, g in ipairs(order) do
		indexed[i] = { g = g, i = i }
	end
	table.sort(indexed, function(a, b)
		if (a.g.required > 0) ~= (b.g.required > 0) then
			return a.g.required > 0
		end
		return a.i < b.i
	end)
	local out = {}
	for _, e in ipairs(indexed) do
		-- Required methods first inside each group too.
		local req, opt = {}, {}
		for _, m in ipairs(e.g.methods) do
			table.insert(m.unimplemented and req or opt, m)
		end
		e.g.methods = vim.list_extend(req, opt)
		table.insert(out, e.g)
	end
	return out
end

local function pick(client, ctx, methods)
	local required = vim.tbl_filter(function(m)
		return m.unimplemented
	end, methods)
	local groups = group(methods)

	local items = {}
	if #required > 0 then
		table.insert(items, {
			text = string.format("★ Implement all required (%d)", #required),
			special = "required",
			covers = required,
		})
	end
	table.insert(items, {
		text = string.format("★ Override all inherited (%d)", #methods),
		special = "all",
		covers = methods,
	})
	for _, g in ipairs(groups) do
		local extra = g.required > 0 and string.format(", %d required", g.required) or ""
		table.insert(items, {
			text = string.format("── %s (%d method%s%s) ──", g.name, #g.methods, #g.methods == 1 and "" or "s", extra),
			covers = g.methods,
		})
		for _, m in ipairs(g.methods) do
			table.insert(items, { text = label(m) .. "   " .. g.name, method = m })
		end
	end

	-- Stubs fetched for the preview, keyed by method.
	local cache = {}

	local function show(pctx, text)
		pctx.preview:reset()
		pctx.preview:set_lines(vim.split(text, "\n"))
		pctx.preview:highlight({ ft = "java" })
	end

	local function preview(pctx)
		local item = pctx.item
		if not item then
			return
		end
		if not item.method then
			-- Group / shortcut rows: list what choosing them adds.
			local lines = { "// Applies to " .. #item.covers .. " method(s):", "" }
			for _, m in ipairs(item.covers) do
				table.insert(lines, string.format("%s(%s)%s", m.name, params_of(m), m.unimplemented and "  // required" or ""))
			end
			show(pctx, table.concat(lines, "\n"))
			return
		end

		local key = key_of(item.method)
		if cache[key] then
			show(pctx, cache[key])
			return
		end
		show(pctx, "// generating preview…")
		local params = { context = ctx.params, overridableMethods = { item.method } }
		client:request("java/addOverridableMethods", params, function(err, edit)
			cache[key] = err and ("// preview failed: " .. err.message) or stub_text(edit or {})
			if pctx.picker.closed then
				return
			end
			-- Only paint if the cursor is still on this row.
			local cur = pctx.picker:current()
			if cur and cur.text == item.text then
				show(pctx, cache[key])
			end
		end, ctx.bufnr)
	end

	--- Method rows currently visible (after the search filter), no group/★ rows.
	local function visible_methods(picker)
		return vim.tbl_filter(function(it)
			return it.method ~= nil
		end, picker.list.items)
	end

	Snacks.picker.pick({
		title = "Override / Implement Methods",
		items = items,
		format = "text",
		preview = preview,
		layout = {
			preset = "select",
			-- The select preset hides the preview and is small; show it and give it room.
			hidden = { "none" },
			layout = { width = 0.7, max_width = 140, height = 0.7, min_height = 12 },
		},
		actions = {
			mark_all_methods = function(picker)
				local visible = visible_methods(picker)
				local all_marked = #visible > 0
				for _, it in ipairs(visible) do
					if not picker.list.selected_map[picker.list:select_key(it)] then
						all_marked = false
						break
					end
				end
				picker.list:set_selected(all_marked and {} or visible)
			end,
			mark_required = function(picker)
				picker.list:set_selected(vim.tbl_filter(function(it)
					return it.method and it.method.unimplemented
				end, picker.list.items))
			end,
			clear_marks = function(picker)
				picker.list:set_selected({})
			end,
		},
		win = {
			input = {
				keys = {
					["<c-e>"] = { "mark_all_methods", mode = { "n", "i" } },
					["<c-y>"] = { "mark_required", mode = { "n", "i" } },
					["<c-x>"] = { "clear_marks", mode = { "n", "i" } },
				},
			},
			list = {
				keys = {
					["<c-e>"] = "mark_all_methods",
					["<c-y>"] = "mark_required",
					["<c-x>"] = "clear_marks",
					["a"] = "mark_all_methods",
					["r"] = "mark_required",
					["x"] = "clear_marks",
				},
			},
		},
		confirm = function(picker, item)
			local chosen = picker:selected({ fallback = true })
			picker:close()
			if not item and #chosen == 0 then
				return
			end

			-- Group and ★ rows expand to everything they cover; duplicates are dropped.
			local out, seen = {}, {}
			local function add(m)
				local key = key_of(m)
				if not seen[key] then
					seen[key] = true
					table.insert(out, m)
				end
			end
			for _, it in ipairs(chosen) do
				if it.method then
					add(it.method)
				elseif it.covers then
					vim.tbl_map(add, it.covers)
				end
			end
			vim.schedule(function()
				apply(client, ctx, out)
			end)
		end,
	})
end

--- Handler for the `java.action.overrideMethodsPrompt` client command.
function M.prompt(_, ctx)
	local client = vim.lsp.get_client_by_id(ctx.client_id)
	if not client then
		return
	end
	client:request("java/listOverridableMethods", ctx.params, function(err, result)
		if err then
			vim.notify("Error getting overridable methods: " .. err.message, vim.log.levels.WARN)
			return
		end
		if not result or not result.methods or #result.methods == 0 then
			vim.notify("No methods to override", vim.log.levels.INFO)
			return
		end
		pick(client, ctx, result.methods)
	end, ctx.bufnr)
end

return M

local _dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local function lrequire(name)
    local key = _dir .. name
    if not package.loaded[key] then
        package.loaded[key] = assert(loadfile(_dir .. name .. ".lua"))()
    end
    return package.loaded[key]
end

local FrameContainer  = require("ui/widget/container/framecontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local Size            = require("ui/size")
local UIManager       = require("ui/uimanager")
local VerticalGroup   = require("ui/widget/verticalgroup")
local VerticalSpan    = require("ui/widget/verticalspan")
local _               = require("i18n")
local T               = require("ffi/util").template

local ScreenBase         = require("screen_base")
local MenuHelper         = require("menu_helper")
local GenProgress        = require("gen_progress")
local KenKenBoard        = lrequire("board")
local KenKenBoardWidget  = lrequire("board_widget")

local GRID_SIZES = { 3, 4, 5, 6, 8 }

-- ---------------------------------------------------------------------------
-- KenKenScreen
-- ---------------------------------------------------------------------------

local GAME_RULES_EN = _([[
KenKen — Rules

Fill the N×N grid with numbers 1 to N so that each row and each column contains each number exactly once (like Sudoku).

Cage constraint:
• Cells are grouped into "cages" labelled with a target number and an arithmetic operation (+, −, ×, ÷).
• The numbers in a cage must produce the target value when the operation is applied.
• For subtraction and division, the operands may be in either order.
• Numbers may repeat within a cage, as long as rows and columns remain valid.

Tap a cell to select it, then tap a digit to fill it in.
]])

local GAME_RULES_FR = [[
KenKen — Règles

Remplissez la grille N×N avec les chiffres de 1 à N de sorte que chaque ligne et colonne contienne chaque chiffre exactement une fois (comme au Sudoku).

Contrainte des cages :
• Les cases sont regroupées en "cages" portant un résultat cible et une opération arithmétique (+, −, ×, ÷).
• Les chiffres d'une cage doivent produire le résultat cible avec l'opération donnée.
• Pour la soustraction et la division, l'ordre des opérandes peut être indifférent.
• Les chiffres peuvent se répéter au sein d'une cage, du moment que les lignes et colonnes restent valides.

Appuyez sur une case pour la sélectionner, puis sur un chiffre pour la remplir.
]]

local KenKenScreen = ScreenBase:extend{}

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function KenKenScreen:init()
    local state = self.plugin:loadState()
    local n     = self.plugin:getSetting("grid_n", 6)
    self.board  = KenKenBoard:new{ n = n, empty = true }
    if not self.board:load(state) then
        local diff = self.plugin:getSetting("difficulty", "medium")
        GenProgress.run(function(on_progress) self.board:generate(diff, on_progress) end)
    end
    self.selected  = nil
    self.note_mode = false
    ScreenBase.init(self)
end

function KenKenScreen:serializeState()
    return self.board:serialize()
end

-- ---------------------------------------------------------------------------
-- Layout
-- ---------------------------------------------------------------------------

function KenKenScreen:buildLayout()
    local n            = self.board.n
    local is_landscape = self:isLandscape()

    -- Title bar with Options menu
    local title_bar = self:buildTitleBar(_("KenKen"), function()
        return {
            { text = _("New game"),           callback = function() self:onNewGame() end },
            self:makeDailyButtonConfig(),
            { text = self:getGridButtonText(), callback = function() self:openGridMenu() end },
            { text = self:getDiffButtonText(), callback = function() self:openDifficultyMenu() end },
            { text = self:getShowButtonText(), callback = function() self:toggleSolution() end },
            self:makeRulesButtonConfig(GAME_RULES_EN, GAME_RULES_FR),
        }
    end)

    -- Digit pad 1..n
    local keys = {}
    for d = 1, n do
        local dv = d
        keys[d] = { id = "digit_" .. d, text = tostring(d), callback = function() self:onDigit(dv) end }
    end
    local number_pad = self:buildNumberPad(keys)
    self.digit_button_refs = {}
    for d = 1, n do
        self.digit_button_refs[d] = number_pad:getButtonById("digit_" .. d)
    end

    -- Bottom bar. Five labels do not fit the landscape side panel on one
    -- row, so there the entry keys and the checks get a row each.
    local note_btn = { id = "note_button", text = self:getNoteButtonText(),
                       callback = function() self:toggleNoteMode() end }
    local erase_btn = { text = _("Erase"), callback = function() self:onErase() end }
    local check_btn = { text = _("Check"), callback = function() self:onCheck() end }
    local hint_btn  = { text = _("Hint"),  callback = function() self:onHint() end }
    local undo_btn  = { id = "undo_button", text = _("Undo"),
                        callback = function() self:onUndo() end }
    local action_bar = self:buildActionBar(is_landscape
        and { { note_btn, erase_btn, undo_btn }, { check_btn, hint_btn } }
        or  { note_btn, erase_btn, check_btn, hint_btn, undo_btn })
    self.note_button = action_bar:getButtonById("note_button")
    self.undo_button = action_bar:getButtonById("undo_button")
    self:_updateUndoButton()

    self.status_text:setMaxWidth(self:getControlsWidth())
    local controls = VerticalGroup:new{
        align = "center",
        self.status_text,
        VerticalSpan:new{ width = Size.span.vertical_large },
        number_pad,
        VerticalSpan:new{ width = Size.span.vertical_default },
        action_bar,
    }

    -- The widget draws its own thick outer border, so the frame only pads.
    local frame_pad = Size.padding.large
    local budget_w, budget_h = self:getBoardBudget(title_bar, controls)
    self.board_widget = KenKenBoardWidget:new{
        board          = self.board,
        max_size       = math.min(budget_w, budget_h) - 2 * frame_pad,
        onCellSelected = function(r, c) self:onCellSelected(r, c) end,
    }
    if self.selected then
        self.board_widget:setSelected(self.selected.r, self.selected.c)
    end
    local board_frame = FrameContainer:new{
        padding    = frame_pad,
        margin     = 0,
        bordersize = 0,
        self.board_widget,
    }

    if is_landscape then
        local content = HorizontalGroup:new{
            align = "center",
            board_frame,
            HorizontalSpan:new{ width = self:getGutter() },
            controls,
        }
        self:buildLandscapeLayout(title_bar, content)
    else
        self:buildPortraitLayout(title_bar, board_frame,
            VerticalGroup:new{ align = "center", controls, VerticalSpan:new{ width = self:getGutter() } })
    end
    self:updateStatus()
end

-- ---------------------------------------------------------------------------
-- Cell interaction
-- ---------------------------------------------------------------------------

function KenKenScreen:onCellSelected(r, c)
    self.selected = { r=r, c=c }
    self.board_widget:setSelected(r, c)
    self.board_widget:refresh()
    self:updateStatus()
end

function KenKenScreen:onDigit(d)
    if not self.selected then return end
    local r, c = self.selected.r, self.selected.c
    local ok, err
    if self.note_mode then
        ok, err = self.board:toggleNote(r, c, d)
    else
        ok, err = self.board:setValue(r, c,
            self.board.user[r][c] == d and 0 or d)
    end
    if ok then
        self.plugin:saveState(self.board:serialize())
        self:_updateUndoButton()
        self:updateStatus(self.board:isSolved() and _("Congratulations! Puzzle solved.") or nil)
    else
        self:updateStatus(err == "given" and _("Cannot edit a given cell.") or nil)
    end
    self.board_widget:refresh()
end

function KenKenScreen:onErase()
    if not self.selected then return end
    local r, c   = self.selected.r, self.selected.c
    local ok, err = self.board:clearCell(r, c)
    if err == "given" then
        self:updateStatus(_("Cannot edit a given cell."))
        return
    end
    if ok then
        self.plugin:saveState(self.board:serialize())
        self:_updateUndoButton()
    end
    self.board_widget:refresh()
    self:updateStatus()
end

-- ---------------------------------------------------------------------------
-- Game actions
-- ---------------------------------------------------------------------------

function KenKenScreen:onNewGame()
    local diff = self.plugin:getSetting("difficulty", "medium")
    local n    = self.plugin:getSetting("grid_n", 6)
    self.board = KenKenBoard:new{ n = n, empty = true }
    GenProgress.run(function(on_progress) self.board:generate(diff, on_progress) end)
    self.selected  = nil
    self.note_mode = false
    self.plugin:saveState(self.board:serialize())
    self:buildLayout()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

function KenKenScreen:onUndo()
    -- board.undo is the UndoStack field, which shadows the :undo() method.
    local ok, msg = KenKenBoard.undo(self.board)
    if ok then
        self.plugin:saveState(self.board:serialize())
        self:_updateUndoButton()
        self.board_widget:refresh()
        self:updateStatus()
    else
        self:updateStatus(msg)
    end
end

function KenKenScreen:onCheck()
    self.board:checkConflicts()
    self.board_widget:refresh()
    local remaining = self.board:getRemainingCells()
    if remaining > 0 then
        self:updateStatus(T(_("Check done. %1 cell(s) remaining."), remaining))
    elseif self.board:isSolved() then
        self:updateStatus(_("Congratulations! Puzzle solved."))
    else
        self:updateStatus(_("Some cells are incorrect."))
    end
end

function KenKenScreen:toggleSolution()
    self.board:toggleSolution()
    self.board_widget:refresh()
    if self.show_button then
        self.show_button:setText(self:getShowButtonText(), self.show_button.width)
    end
    self:updateStatus()
end

function KenKenScreen:toggleNoteMode()
    self.note_mode = not self.note_mode
    if self.note_button then
        self.note_button:setText(self:getNoteButtonText(), self.note_button.width)
    end
    self:updateStatus()
end

-- ---------------------------------------------------------------------------
-- Menus
-- ---------------------------------------------------------------------------

function KenKenScreen:openGridMenu()
    local sizes = {}
    for _, sz in ipairs(GRID_SIZES) do
        sizes[#sizes+1] = { id=sz, text=sz .. "\xC3\x97" .. sz }
    end
    MenuHelper.openSizeMenu{
        title     = _("Select size"),
        sizes     = sizes,
        current   = self.plugin:getSetting("grid_n", 6),
        parent    = self,
        on_select = function(sz)
            if sz ~= self.board.n then
                self.plugin:saveSetting("grid_n", sz)
                self:onNewGame()
            end
        end,
    }
end

function KenKenScreen:openDifficultyMenu()
    MenuHelper.openDifficultyMenu{
        current   = self.plugin:getSetting("difficulty", "medium"),
        parent    = self,
        on_select = function(id)
            self.plugin:saveSetting("difficulty", id)
            if self.diff_button then
                self.diff_button:setText(self:getDiffButtonText(), self.diff_button.width)
            end
            self:onNewGame()
        end,
    }
end

-- ---------------------------------------------------------------------------
-- Status bar
-- ---------------------------------------------------------------------------

function KenKenScreen:updateStatus(msg)
    local status
    if msg then
        status = msg
    elseif self.board:isShowingSolution() then
        status = _("Solution is shown; editing is disabled.")
    elseif self.board:isSolved() then
        status = _("Congratulations! Puzzle solved.")
    else
        local diff  = self.plugin:getSetting("difficulty", "medium")
        local label = MenuHelper.DIFFICULTY_LABELS[diff] or diff
        -- Cage of the selected cell: its label can be hard to read on a
        -- dense grid, so the status spells it out.
        local cage_str
        if self.selected then
            local cage = self.board.cages[self.board.cage_of[self.selected.r][self.selected.c]]
            if cage then cage_str = T(_("Cage: %1"), self.board:getCageLabel(cage)) end
        end
        status = self:joinStatus(
            T("%1×%2", self.board.n, self.board.n),
            label,
            T(_("Empty: %1"), self.board:getRemainingCells()),
            cage_str)
    end
    ScreenBase.updateStatus(self, status)
    -- Every move, hint, undo and reveal ends with a status update, so this
    -- is where the bar learns that the round ended (or was undone).
    self:refreshActionBar()
end

-- ---------------------------------------------------------------------------
-- Button text helpers
-- ---------------------------------------------------------------------------

function KenKenScreen:getGridButtonText()
    return T(_("Size: %1"), self.board.n .. "\xC3\x97" .. self.board.n)
end

function KenKenScreen:getDiffButtonText()
    local diff  = self.plugin:getSetting("difficulty", "medium")
    local label = MenuHelper.DIFFICULTY_LABELS[diff] or diff
    return T(_("Difficulty: %1"), label)
end

function KenKenScreen:getShowButtonText()
    return self.board:isShowingSolution() and _("Hide solution") or _("Show solution")
end

function KenKenScreen:getNoteButtonText()
    -- Same strings as the sudoku family ("Notes : actif / inactif").
    return self.note_mode and _("Note: On") or _("Note: Off")
end

function KenKenScreen:_updateUndoButton()
    if not self.undo_button then return end
    self.undo_button:enableDisable(self.board:canUndo())
end

-- Records (game-common's puzzle_stats.lua): nil until the player solves the
-- puzzle; a hint or the solution shown keeps it out of the records. While the
-- solution is shown the grid reads as solved: that is not the player's.
function KenKenScreen:solveRecord()
    if self.board:isShowingSolution() or not self.board:isSolved() then return nil end
    return { size = T("%1×%1", self.board.n), level = self.plugin:getSetting("difficulty", "medium") }
end

-- A shown solution can be hidden again, so it does not end the round.
function KenKenScreen:isRoundOver()
    return self.board:isSolved() and not self.board:isShowingSolution()
end

return KenKenScreen

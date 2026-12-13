--!strict
-- Tests for Score. `umbilical test` requires every ModuleScript named `*.spec` and reads the table it returns.

-- In Studio, `umbilical test` runs a copy of this module, outside the folder, and a module stays cached once
-- required: so require a fresh copy of Score, by its full path. Lune has no `game` and requires the file.
-- The cast is for the type checker, which cannot follow a require of a copy.
local Score = if game
	then (require :: any)(game:GetService("ReplicatedStorage").Shared.Score:Clone())
	else require("./Score")

local passed = 0
local failures: { string } = {}

local function expect(name: string, actual: number, expected: number)
	if actual == expected then
		passed += 1
	else
		local message = `{name}: expected {expected}, got {actual}`
		table.insert(failures, message)
		-- Shows in Studio's Output window and in `umbilical logs`.
		warn(message)
	end
end

expect("streakBonus(1)", Score.streakBonus(1), 0)
expect("streakBonus(2)", Score.streakBonus(2), 0)
expect("streakBonus(3)", Score.streakBonus(3), 1)
expect("streakBonus(4)", Score.streakBonus(4), 1)
expect("streakBonus(6)", Score.streakBonus(6), 2)
expect("streakBonus(9)", Score.streakBonus(9), 3)
expect("total({})", Score.total({}), 0)
expect("total({ 5, 5 })", Score.total({ 5, 5 }), 10)
expect("total({ 1, 2, 1 })", Score.total({ 1, 2, 1 }), 5)

return { passed = passed, failed = #failures, failures = failures }

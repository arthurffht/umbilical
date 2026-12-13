--!strict
-- Scoring for Lantern Run, a small game about collecting coins by lantern light. Pure Luau: no Roblox services.

local Score = {}

-- The bonus for a streak of coins collected in a row: +1 for every full 3 of them.
function Score.streakBonus(streak: number): number
	return (streak - 1) // 3
end

-- The points for one unbroken streak: the value of each coin plus the streak bonus.
function Score.total(coins: { number }): number
	local sum = 0
	for _, value in coins do
		sum += value
	end
	return sum + Score.streakBonus(#coins)
end

return Score

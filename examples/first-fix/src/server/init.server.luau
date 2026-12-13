--!strict
-- Lantern Run's server: scores a sample round when the game starts.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Score = require(ReplicatedStorage.Shared.Score)

local coins = { 1, 1, 5, 1, 1, 1 }
print(`Lantern Run: {#coins} coins in a row are worth {Score.total(coins)} points`)

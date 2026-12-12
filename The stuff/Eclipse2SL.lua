local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local localPlayer = Players.LocalPlayer
local playerGui = localPlayer:WaitForChild("PlayerGui")

local POW2 = {}
do
	local v = 1
	for i = 0, 32 do
		POW2[i] = v
		v = v * 2
	end
end

local B64_LOOKUP = {}
do
	local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	for i = 1, #alphabet do
		B64_LOOKUP[string.byte(alphabet, i)] = i - 1
	end
	B64_LOOKUP[string.byte("-")] = 62
	B64_LOOKUP[string.byte("_")] = 63
end

local function decodeBase64(str)
	local bytes = {}
	local n = 0
	local acc = 0
	local bits = 0
	for i = 1, #str do
		local b = string.byte(str, i)
		local val = B64_LOOKUP[b]
		if val ~= nil then
			acc = acc * 64 + val
			bits = bits + 6
			if bits >= 8 then
				bits = bits - 8
				local div = POW2[bits]
				local outByte = math.floor(acc / div)
				acc = acc - outByte * div
				n = n + 1
				bytes[n] = outByte
			end
		end
	end
	return bytes
end

local LL_DEFAULT_DIST = {
	4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
	2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
	-1, -1, -1, -1
}
local ML_DEFAULT_DIST = {
	1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
	-1, -1, -1, -1, -1
}
local OF_DEFAULT_DIST = {
	1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1
}

local LL_BASE = {
	0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
	16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096,
	8192, 16384, 32768, 65536
}
local LL_BITS = {
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12,
	13, 14, 15, 16
}
local ML_BASE = {
	3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18,
	19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34,
	35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
	4099, 8195, 16387, 32771, 65539
}
local ML_BITS = {
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11,
	12, 13, 14, 15, 16
}

local function bitLength(n)
	local b = 0
	while n > 0 do
		n = math.floor(n / 2)
		b = b + 1
	end
	return b
end

local function createBackwardBitReader(data, startIdx, endIdx)
	local lastByte = data[endIdx]
	if not lastByte or lastByte == 0 then
		error("Invalid Zstd bitstream: trailing byte is zero")
	end
	local hb = bitLength(lastByte) - 1
	local container = lastByte % POW2[hb]
	return {
		data = data,
		startIdx = startIdx,
		bytePos = endIdx - 1,
		container = container,
		bits = hb
	}
end

local function brEnsure(br, n)
	while br.bits < n and br.bytePos >= br.startIdx do
		br.container = br.container * 256 + br.data[br.bytePos]
		br.bits = br.bits + 8
		br.bytePos = br.bytePos - 1
	end
end

local function brReadBits(br, n)
	if n == 0 then
		return 0
	end
	brEnsure(br, n)
	if br.bits < n then
		local val = br.container * POW2[n - br.bits]
		br.container = 0
		br.bits = 0
		return val
	end
	br.bits = br.bits - n
	local div = POW2[br.bits]
	local val = math.floor(br.container / div)
	br.container = br.container - val * div
	return val
end

local function fseBuildDTable(norm, tableLog)
	local tableSize = POW2[tableLog]
	local highThresh = tableSize - 1
	local tempSym = {}
	local isLowProb = {}
	local symbolNext = {}
	for i = 1, #norm do
		local n = norm[i]
		if n == -1 then
			tempSym[highThresh + 1] = i - 1
			isLowProb[highThresh + 1] = true
			highThresh = highThresh - 1
			symbolNext[i] = 1
		else
			symbolNext[i] = n
		end
	end
	local step = math.floor(tableSize / 2) + math.floor(tableSize / 8) + 3
	local mask = tableSize - 1
	local pos = 0
	for i = 1, #norm do
		local n = norm[i]
		if n > 0 then
			local s = i - 1
			for _ = 1, n do
				tempSym[pos + 1] = s
				pos = bit32.band(pos + step, mask)
				while pos > highThresh do
					pos = bit32.band(pos + step, mask)
				end
			end
		end
	end
	local res = {}
	for u = 1, tableSize do
		local s = tempSym[u]
		if isLowProb[u] then
			res[u] = { s, tableLog, 0 }
		else
			local nextState = symbolNext[s + 1]
			symbolNext[s + 1] = nextState + 1
			local nbBits = tableLog - (bitLength(nextState) - 1)
			local newStateBase = nextState * POW2[nbBits] - tableSize
			res[u] = { s, nbBits, newStateBase }
		end
	end
	return res
end

local function fseReadNCount(data, pos, maxSym)
	local bitBuf = 0
	local bitCnt = 0
	local function ensure(n)
		while bitCnt < n and pos <= #data do
			bitBuf = bitBuf + data[pos] * POW2[bitCnt]
			bitCnt = bitCnt + 8
			pos = pos + 1
		end
	end
	local function getBits(n)
		ensure(n)
		local mod = POW2[n]
		local v = bitBuf % mod
		bitBuf = math.floor(bitBuf / mod)
		bitCnt = bitCnt - n
		return v
	end
	local function peekBits(n)
		ensure(n)
		return bitBuf % POW2[n]
	end

	local accuracyLog = getBits(4) + 5
	local remaining = POW2[accuracyLog] + 1
	local threshold = POW2[accuracyLog]
	local nbBits = accuracyLog + 1
	local norm = {}
	local charnum = 0
	local previous0 = false

	while remaining > 1 and charnum <= maxSym do
		if previous0 then
			local n0 = charnum
			while peekBits(2) == 3 do
				getBits(2)
				n0 = n0 + 3
			end
			n0 = n0 + getBits(2)
			while charnum < n0 and charnum <= maxSym do
				charnum = charnum + 1
				norm[charnum] = 0
			end
			if charnum > maxSym then
				break
			end
		end
		local maxVal = (2 * threshold - 1) - remaining
		local lowBits = nbBits - 1
		local val = peekBits(lowBits)
		local count
		if val < maxVal then
			getBits(lowBits)
			count = val
		else
			val = getBits(nbBits)
			if val >= threshold then
				val = val - maxVal
			end
			count = val
		end
		count = count - 1
		if count < 0 then
			remaining = remaining - (-count)
		else
			remaining = remaining - count
		end
		charnum = charnum + 1
		norm[charnum] = count
		previous0 = (count == 0)
		while remaining < threshold do
			nbBits = nbBits - 1
			threshold = math.floor(threshold / 2)
		end
	end

	pos = pos - math.floor(bitCnt / 8)
	return norm, accuracyLog, pos
end

local function huffDecodeFseWeights(data, startIdx, endIdx)
	local norm, al, hdrEnd = fseReadNCount(data, startIdx, 12)
	local table = fseBuildDTable(norm, al)
	local br = createBackwardBitReader(data, hdrEnd, endIdx)
	local s1 = brReadBits(br, al)
	local s2 = brReadBits(br, al)
	local weights = {}
	local wCount = 0
	while true do
		local e1 = table[s1 + 1]
		wCount = wCount + 1
		weights[wCount] = e1[1]
		local remBits1 = br.bits + (br.bytePos - br.startIdx + 1) * 8
		if remBits1 < e1[2] then
			local e2 = table[s2 + 1]
			wCount = wCount + 1
			weights[wCount] = e2[1]
			break
		end
		s1 = e1[3] + brReadBits(br, e1[2])

		local e2 = table[s2 + 1]
		wCount = wCount + 1
		weights[wCount] = e2[1]
		local remBits2 = br.bits + (br.bytePos - br.startIdx + 1) * 8
		if remBits2 < e2[2] then
			local e1Last = table[s1 + 1]
			wCount = wCount + 1
			weights[wCount] = e1Last[1]
			break
		end
		s2 = e2[3] + brReadBits(br, e2[2])
	end
	return weights
end

local function huffBuildDTable(weights)
	local weightSum = 0
	for i = 1, #weights do
		local w = weights[i]
		if w > 0 then
			weightSum = weightSum + POW2[w - 1]
		end
	end
	local maxBits = bitLength(weightSum)
	local lastW = bitLength(POW2[maxBits] - weightSum)
	local fullWeights = {}
	for i = 1, #weights do
		fullWeights[i] = weights[i]
	end
	fullWeights[#weights + 1] = lastW

	local rankCount = {}
	for w = 0, maxBits do
		rankCount[w + 1] = 0
	end
	for i = 1, #fullWeights do
		local w = fullWeights[i]
		if w > 0 then
			rankCount[w + 1] = rankCount[w + 1] + 1
		end
	end

	local rankStart = {}
	local cur = 0
	for w = 1, maxBits do
		rankStart[w + 1] = cur
		cur = cur + rankCount[w + 1] * POW2[w - 1]
	end

	local tableSize = POW2[maxBits]
	local table = {}
	for i = 1, #fullWeights do
		local w = fullWeights[i]
		if w > 0 then
			local sym = i - 1
			local nbBits = maxBits + 1 - w
			local lenEntries = POW2[w - 1]
			local startPos = rankStart[w + 1]
			rankStart[w + 1] = startPos + lenEntries
			for idx = startPos + 1, startPos + lenEntries do
				table[idx] = { sym, nbBits }
			end
		end
	end
	return table, maxBits, tableSize
end

local function huffDecodeStream(data, startIdx, endIdx, table, maxBits, expectedLen, outArr, outPos)
	local br = createBackwardBitReader(data, startIdx, endIdx)
	local mask = POW2[maxBits] - 1
	for _ = 1, expectedLen do
		brEnsure(br, maxBits)
		local idx
		if br.bits >= maxBits then
			idx = bit32.band(math.floor(br.container / POW2[br.bits - maxBits]), mask)
		else
			idx = bit32.band(br.container * POW2[maxBits - br.bits], mask)
		end
		local entry = table[idx + 1]
		local nbBits = entry[2]
		br.bits = br.bits - nbBits
		br.container = br.container % POW2[br.bits]
		outPos = outPos + 1
		outArr[outPos] = entry[1]
	end
	return outPos
end

local function decompressZstd(data)
	local pos = 1
	local magic = data[1] + data[2] * 256 + data[3] * 65536 + data[4] * 16777216
	if magic ~= 0xFD2FB528 then
		error("Invalid Zstd magic number")
	end
	pos = 5
	local fhd = data[pos]
	pos = pos + 1
	local fcsFlag = math.floor(fhd / 64)
	local singleSeg = bit32.btest(fhd, 32)
	local dictIdFlag = bit32.band(fhd, 3)

	if not singleSeg then
		pos = pos + 1
	end
	local dictBytes = { 0, 1, 2, 4 }
	pos = pos + dictBytes[dictIdFlag + 1]
	if fcsFlag == 0 then
		if singleSeg then
			pos = pos + 1
		end
	elseif fcsFlag == 1 then
		pos = pos + 2
	elseif fcsFlag == 2 then
		pos = pos + 4
	elseif fcsFlag == 3 then
		pos = pos + 8
	end

	local out = {}
	local outLen = 0
	local prevHuffTable, prevHuffMaxBits = nil, 0
	local prevLL, prevOF, prevML = nil, nil, nil
	local rep1, rep2, rep3 = 1, 4, 8

	while pos <= #data do
		local bh = data[pos] + data[pos + 1] * 256 + data[pos + 2] * 65536
		pos = pos + 3
		local lastBlock = bit32.band(bh, 1)
		local blockType = bit32.band(math.floor(bh / 2), 3)
		local blockSize = math.floor(bh / 8)

		if blockType == 0 then
			for i = 0, blockSize - 1 do
				outLen = outLen + 1
				out[outLen] = data[pos + i]
			end
			pos = pos + blockSize
		elseif blockType == 1 then
			local b = data[pos]
			pos = pos + 1
			for _ = 1, blockSize do
				outLen = outLen + 1
				out[outLen] = b
			end
		elseif blockType == 2 then
			local blockEnd = pos + blockSize - 1
			local b0 = data[pos]
			local litType = bit32.band(b0, 3)
			local sizeFmt = bit32.band(math.floor(b0 / 4), 3)
			local literals = {}
			local litLenTotal = 0

			if litType == 0 or litType == 1 then
				if bit32.band(sizeFmt, 1) == 0 then
					litLenTotal = math.floor(b0 / 8)
					pos = pos + 1
				elseif sizeFmt == 1 then
					litLenTotal = math.floor(b0 / 16) + data[pos + 1] * 16
					pos = pos + 2
				else
					litLenTotal = math.floor(b0 / 16) + data[pos + 1] * 16 + data[pos + 2] * 4096
					pos = pos + 3
				end
				if litType == 0 then
					for i = 1, litLenTotal do
						literals[i] = data[pos + i - 1]
					end
					pos = pos + litLenTotal
				else
					local b = data[pos]
					pos = pos + 1
					for i = 1, litLenTotal do
						literals[i] = b
					end
				end
			else
				local compSize = 0
				local fourStreams = false
				if sizeFmt == 0 or sizeFmt == 1 then
					local v = data[pos] + data[pos + 1] * 256 + data[pos + 2] * 65536
					litLenTotal = bit32.band(math.floor(v / 16), 0x3FF)
					compSize = bit32.band(math.floor(v / 16384), 0x3FF)
					pos = pos + 3
					fourStreams = (sizeFmt == 1)
				elseif sizeFmt == 2 then
					local v = data[pos] + data[pos + 1] * 256 + data[pos + 2] * 65536 + data[pos + 3] * 16777216
					litLenTotal = bit32.band(math.floor(v / 16), 0x3FFF)
					compSize = bit32.band(math.floor(v / 262144), 0x3FFF)
					pos = pos + 4
					fourStreams = true
				else
					local v = data[pos] + data[pos + 1] * 256 + data[pos + 2] * 65536 + data[pos + 3] * 16777216 + data[pos + 4] * 4294967296
					litLenTotal = math.floor(v / 16) % 262144
					compSize = math.floor(v / 4194304) % 262144
					pos = pos + 5
					fourStreams = true
				end

				local litEnd = pos + compSize - 1
				local huffTable, huffMaxBits
				if litType == 2 then
					local hb = data[pos]
					pos = pos + 1
					local weights
					if hb < 128 then
						weights = huffDecodeFseWeights(data, pos, pos + hb - 1)
						pos = pos + hb
					else
						local numW = hb - 127
						weights = {}
						local wi = 0
						for i = 1, numW, 2 do
							local bv = data[pos]
							pos = pos + 1
							wi = wi + 1
							weights[wi] = math.floor(bv / 16)
							if i + 1 <= numW then
								wi = wi + 1
								weights[wi] = bv % 16
							end
						end
					end
					huffTable, huffMaxBits = huffBuildDTable(weights)
					prevHuffTable, prevHuffMaxBits = huffTable, huffMaxBits
				else
					huffTable, huffMaxBits = prevHuffTable, prevHuffMaxBits
				end

				if not fourStreams then
					huffDecodeStream(data, pos, litEnd, huffTable, huffMaxBits, litLenTotal, literals, 0)
				else
					local s1 = data[pos] + data[pos + 1] * 256
					local s2 = data[pos + 2] + data[pos + 3] * 256
					local s3 = data[pos + 4] + data[pos + 5] * 256
					local p0 = pos + 6
					local p1 = p0 + s1
					local p2 = p1 + s2
					local p3 = p2 + s3
					local q = math.floor((litLenTotal + 3) / 4)
					local lp = 0
					lp = huffDecodeStream(data, p0, p1 - 1, huffTable, huffMaxBits, q, literals, lp)
					lp = huffDecodeStream(data, p1, p2 - 1, huffTable, huffMaxBits, q, literals, lp)
					lp = huffDecodeStream(data, p2, p3 - 1, huffTable, huffMaxBits, q, literals, lp)
					huffDecodeStream(data, p3, litEnd, huffTable, huffMaxBits, litLenTotal - 3 * q, literals, lp)
				end
				pos = litEnd + 1
			end

			local sb0 = data[pos]
			pos = pos + 1
			local nbSeq
			if sb0 == 0 then
				nbSeq = 0
			elseif sb0 < 128 then
				nbSeq = sb0
			elseif sb0 < 255 then
				nbSeq = (sb0 - 128) * 256 + data[pos]
				pos = pos + 1
			else
				nbSeq = data[pos] + data[pos + 1] * 256 + 0x7F00
				pos = pos + 2
			end

			local litPos = 1
			if nbSeq > 0 then
				local modes = data[pos]
				pos = pos + 1
				local llMode = bit32.band(math.floor(modes / 64), 3)
				local ofMode = bit32.band(math.floor(modes / 16), 3)
				local mlMode = bit32.band(math.floor(modes / 4), 3)

				local function getSeqTable(mode, defaultDist, defaultLog, maxSym, prev)
					if mode == 0 then
						return fseBuildDTable(defaultDist, defaultLog), defaultLog
					elseif mode == 1 then
						local sym = data[pos]
						pos = pos + 1
						return { { sym, 0, 0 } }, 0
					elseif mode == 2 then
						local norm, al, nextPos = fseReadNCount(data, pos, maxSym)
						pos = nextPos
						return fseBuildDTable(norm, al), al
					else
						return prev[1], prev[2]
					end
				end

				local llTable, llLog = getSeqTable(llMode, LL_DEFAULT_DIST, 6, 35, prevLL)
				local ofTable, ofLog = getSeqTable(ofMode, OF_DEFAULT_DIST, 5, 31, prevOF)
				local mlTable, mlLog = getSeqTable(mlMode, ML_DEFAULT_DIST, 6, 52, prevML)
				prevLL = { llTable, llLog }
				prevOF = { ofTable, ofLog }
				prevML = { mlTable, mlLog }

				local br = createBackwardBitReader(data, pos, blockEnd)
				local llState = brReadBits(br, llLog)
				local ofState = brReadBits(br, ofLog)
				local mlState = brReadBits(br, mlLog)

				for i = 1, nbSeq do
					local llEntry = llTable[llState + 1]
					local ofEntry = ofTable[ofState + 1]
					local mlEntry = mlTable[mlState + 1]

					local ofBitsExtra = ofEntry[1]
					local ofVal = 1
					if ofBitsExtra > 0 then
						ofVal = POW2[ofBitsExtra] + brReadBits(br, ofBitsExtra)
					end
					local mlSym = mlEntry[1]
					local mlVal = ML_BASE[mlSym + 1] + brReadBits(br, ML_BITS[mlSym + 1])
					local llSym = llEntry[1]
					local llVal = LL_BASE[llSym + 1] + brReadBits(br, LL_BITS[llSym + 1])

					if i < nbSeq then
						llState = llEntry[3] + brReadBits(br, llEntry[2])
						mlState = mlEntry[3] + brReadBits(br, mlEntry[2])
						ofState = ofEntry[3] + brReadBits(br, ofEntry[2])
					end

					local offset
					if ofBitsExtra > 1 then
						offset = ofVal - 3
						rep3 = rep2
						rep2 = rep1
						rep1 = offset
					else
						local repIdx
						if ofBitsExtra == 0 then
							if llVal == 0 then
								repIdx = 1
							else
								repIdx = 0
							end
						else
							if llVal == 0 then
								repIdx = ofVal
							else
								repIdx = ofVal - 1
							end
						end
						if repIdx == 0 then
							offset = rep1
						elseif repIdx == 1 then
							offset = rep2
							rep2 = rep1
							rep1 = offset
						elseif repIdx == 2 then
							offset = rep3
							rep3 = rep2
							rep2 = rep1
							rep1 = offset
						else
							offset = rep1 - 1
							rep3 = rep2
							rep2 = rep1
							rep1 = offset
						end
					end

					if llVal > 0 then
						for _ = 1, llVal do
							outLen = outLen + 1
							out[outLen] = literals[litPos]
							litPos = litPos + 1
						end
					end
					for _ = 1, mlVal do
						outLen = outLen + 1
						out[outLen] = out[outLen - offset]
					end
				end
			end

			while litPos <= litLenTotal do
				outLen = outLen + 1
				out[outLen] = literals[litPos]
				litPos = litPos + 1
			end
			pos = blockEnd + 1
		else
			error("Unsupported Zstd block type: " .. tostring(blockType))
		end

		if lastBlock == 1 then
			break
		end
	end

	local chunks = {}
	local cCount = 0
	for i = 1, outLen, 4096 do
		local last = math.min(outLen, i + 4095)
		cCount = cCount + 1
		chunks[cCount] = string.char(table.unpack(out, i, last))
	end
	return table.concat(chunks)
end

local SUPPORTED_EASING = {
	Linear = Enum.PoseEasingStyle.Linear,
	Constant = Enum.PoseEasingStyle.Constant,
	Elastic = Enum.PoseEasingStyle.Elastic,
	Cubic = Enum.PoseEasingStyle.Cubic,
	Bounce = Enum.PoseEasingStyle.Bounce,
	CubicV2 = Enum.PoseEasingStyle.CubicV2
}

local SUPPORTED_DIRECTION = {
	In = Enum.PoseEasingDirection.In,
	Out = Enum.PoseEasingDirection.Out,
	InOut = Enum.PoseEasingDirection.InOut,
	Automatic = Enum.PoseEasingDirection.InOut
}

local function evalCubicBezier(x1, y1, x2, y2, u)
	if u <= 0 then
		return 0
	end
	if u >= 1 then
		return 1
	end
	local lo = 0
	local hi = 1
	local t = u
	for _ = 1, 18 do
		t = (lo + hi) * 0.5
		local omt = 1 - t
		local bx = 3 * omt * omt * t * x1 + 3 * omt * t * t * x2 + t * t * t
		if bx < u then
			lo = t
		else
			hi = t
		end
	end
	local omt = 1 - t
	return 3 * omt * omt * t * y1 + 3 * omt * t * t * y2 + t * t * t
end

local function evalEasingAlpha(styleName, dirName, bezierPts, u)
	if u <= 0 then
		return 0
	end
	if u >= 1 then
		return 1
	end
	if styleName == "Constant" then
		return 0
	end
	if styleName == "Linear" or styleName == nil then
		return u
	end
	if styleName == "Bezier" and type(bezierPts) == "table" and #bezierPts >= 4 then
		return evalCubicBezier(bezierPts[1], bezierPts[2], bezierPts[3], bezierPts[4], u)
	end
	local enumStyle = Enum.EasingStyle.Linear
	if styleName == "Cubic" or styleName == "CubicV2" then
		enumStyle = Enum.EasingStyle.Cubic
	elseif styleName == "Elastic" then
		enumStyle = Enum.EasingStyle.Elastic
	elseif styleName == "Bounce" then
		enumStyle = Enum.EasingStyle.Bounce
	elseif styleName == "Quad" then
		enumStyle = Enum.EasingStyle.Quad
	elseif styleName == "Quart" then
		enumStyle = Enum.EasingStyle.Quart
	elseif styleName == "Quint" then
		enumStyle = Enum.EasingStyle.Quint
	elseif styleName == "Sine" then
		enumStyle = Enum.EasingStyle.Sine
	elseif styleName == "Exponential" then
		enumStyle = Enum.EasingStyle.Exponential
	elseif styleName == "Back" then
		enumStyle = Enum.EasingStyle.Back
	end
	local enumDir = Enum.EasingDirection.InOut
	if dirName == "In" then
		enumDir = Enum.EasingDirection.In
	elseif dirName == "Out" then
		enumDir = Enum.EasingDirection.Out
	end
	return TweenService:GetValue(u, enumStyle, enumDir)
end

local R6_PARENTS = {
	HumanoidRootPart = nil,
	Torso = "HumanoidRootPart",
	Head = "Torso",
	["Left Arm"] = "Torso",
	["Right Arm"] = "Torso",
	["Left Leg"] = "Torso",
	["Right Leg"] = "Torso"
}

local R15_PARENTS = {
	HumanoidRootPart = nil,
	LowerTorso = "HumanoidRootPart",
	UpperTorso = "LowerTorso",
	Head = "UpperTorso",
	LeftUpperArm = "UpperTorso",
	LeftLowerArm = "LeftUpperArm",
	LeftHand = "LeftLowerArm",
	RightUpperArm = "UpperTorso",
	RightLowerArm = "RightUpperArm",
	RightHand = "RightLowerArm",
	LeftUpperLeg = "LowerTorso",
	LeftLowerLeg = "LeftUpperLeg",
	LeftFoot = "LeftLowerLeg",
	RightUpperLeg = "LowerTorso",
	RightLowerLeg = "RightUpperLeg",
	RightFoot = "RightLowerLeg"
}

local function arrayToCFrame(arr)
	return CFrame.new(
		arr[1], arr[2], arr[3],
		arr[4], arr[5], arr[6],
		arr[7], arr[8], arr[9],
		arr[10], arr[11], arr[12]
	)
end

local function buildPoseHierarchy(poseMap, parentMap)
	local roots = {}
	for partName, pose in pairs(poseMap) do
		local pName = parentMap[partName]
		if pName and poseMap[pName] then
			pose.Parent = poseMap[pName]
		else
			if partName == "HumanoidRootPart" then
				table.insert(roots, pose)
			else
				local rootPose = poseMap["HumanoidRootPart"]
				if not rootPose then
					rootPose = Instance.new("Pose")
					rootPose.Name = "HumanoidRootPart"
					rootPose.Weight = 0
					poseMap["HumanoidRootPart"] = rootPose
					table.insert(roots, rootPose)
				end
				local cursor = pName
				local chain = { pose }
				while cursor and not poseMap[cursor] do
					local mid = Instance.new("Pose")
					mid.Name = cursor
					mid.Weight = 0
					poseMap[cursor] = mid
					table.insert(chain, mid)
					cursor = parentMap[cursor]
				end
				for idx = 1, #chain - 1 do
					chain[idx].Parent = chain[idx + 1]
				end
				local topNode = chain[#chain]
				local topParentName = parentMap[topNode.Name]
				if topParentName and poseMap[topParentName] then
					topNode.Parent = poseMap[topParentName]
				else
					topNode.Parent = rootPose
				end
			end
		end
	end
	return roots
end

local function parseEclipseProject(encodedStr)
	local trimmed = string.gsub(encodedStr, "^%s*(.-)%s*$", "%1")
	if string.sub(trimmed, 1, 4) == "EA1-" then
		trimmed = string.sub(trimmed, 5)
	end
	local rawBytes = decodeBase64(trimmed)
	if #rawBytes < 8 then
		error("Encoded string is too short or invalid")
	end
	local jsonStr = decompressZstd(rawBytes)
	return HttpService:JSONDecode(jsonStr)
end

local function buildKeyframeSequence(data)
	local projectName = data.name or "EclipseProject"
	local cleanProjName = string.gsub(projectName, "%s+", "")
	local dateStr = os.date("%b%d")
	local warnings = {}

	local function reportUnsupported(thingName)
		local msg = "Unable to Unpack " .. localPlayer.Name .. "." .. cleanProjName .. "." .. dateStr .. "." .. thingName
		warn(msg)
		table.insert(warnings, msg)
	end

	if data.camera ~= nil or data.cameraTracks ~= nil or data.cameras ~= nil then
		reportUnsupported("Camera")
	end
	if data.props ~= nil or data.objects ~= nil or data.parts ~= nil then
		reportUnsupported("Props")
	end
	if data.lights ~= nil then
		reportUnsupported("Lights")
	end
	if data.sounds ~= nil or data.audio ~= nil then
		reportUnsupported("Audio")
	end
	if data.effects ~= nil or data.particles ~= nil then
		reportUnsupported("Effects")
	end

	local rigs = data.rigs
	if type(rigs) ~= "table" or #rigs == 0 then
		reportUnsupported("EmptyProject")
		error("No rigs found in Eclipse project")
	end

	if #rigs > 1 then
		reportUnsupported("MultiRig")
	end

	local primaryRig = nil
	for i = 1, #rigs do
		local r = rigs[i]
		local k = r.kind
		if k == "R6" or k == "R15" then
			if not primaryRig then
				primaryRig = r
			end
		else
			reportUnsupported("CustomRig")
		end
	end

	if not primaryRig then
		primaryRig = rigs[1]
	end

	local rigKind = primaryRig.kind or "R6"
	local parentMap = R6_PARENTS
	if rigKind == "R15" then
		parentMap = R15_PARENTS
	end

	local fps = tonumber(data.fps) or 60
	local tracks = primaryRig.tracks or {}
	local needsBake = false
	local maxFrame = tonumber(data.endFrame) or 0

	local parsedTracks = {}
	for partName, keyList in pairs(tracks) do
		if type(keyList) == "table" and #keyList > 0 then
			local list = {}
			for idx = 1, #keyList do
				local entry = keyList[idx]
				local frame = tonumber(entry[1]) or 0
				local cfArr = entry[2]
				local easingName = entry[3] or "Linear"
				local dirName = entry[4] or "InOut"
				local bezierPts = entry[5]
				if frame > maxFrame then
					maxFrame = frame
				end
				if not SUPPORTED_EASING[easingName] then
					needsBake = true
				end
				table.insert(list, {
					frame = frame,
					cf = arrayToCFrame(cfArr),
					easing = easingName,
					dir = dirName,
					bezier = bezierPts
				})
			end
			table.sort(list, function(a, b)
				return a.frame < b.frame
			end)
			parsedTracks[partName] = list
		end
	end

	local kfSeq = Instance.new("KeyframeSequence")
	kfSeq.Name = projectName
	kfSeq.Loop = (data.loop == true)
	kfSeq.Priority = Enum.AnimationPriority.Action

	local totalTime = maxFrame / fps
	local finalKeyframeCount = 0

	if needsBake then
		local bakeFps = 60
		local totalBakedFrames = math.max(1, math.floor(totalTime * bakeFps + 0.5))
		if totalBakedFrames > 900 then
			reportUnsupported("HighKeyframeCount")
		end
		for f = 0, totalBakedFrames do
			if f > 0 and f % 60 == 0 then
				task.wait()
			end
			local t = f / bakeFps
			local srcFrame = t * fps
			local kf = Instance.new("Keyframe")
			kf.Name = "Baked_" .. tostring(f)
			kf.Time = t

			local poseMap = {}
			for partName, list in pairs(parsedTracks) do
				local cf
				if #list == 1 or srcFrame <= list[1].frame then
					cf = list[1].cf
				elseif srcFrame >= list[#list].frame then
					cf = list[#list].cf
				else
					local k0 = list[1]
					local k1 = list[#list]
					for i = 1, #list - 1 do
						if srcFrame >= list[i].frame and srcFrame <= list[i + 1].frame then
							k0 = list[i]
							k1 = list[i + 1]
							break
						end
					end
					local span = k1.frame - k0.frame
					local u = 0
					if span > 0 then
						u = (srcFrame - k0.frame) / span
					end
					local alpha = evalEasingAlpha(k0.easing, k0.dir, k0.bezier, u)
					cf = k0.cf:Lerp(k1.cf, alpha)
				end

				local pose = Instance.new("Pose")
				pose.Name = partName
				pose.CFrame = cf
				pose.Weight = 1
				pose.EasingStyle = Enum.PoseEasingStyle.Linear
				pose.EasingDirection = Enum.PoseEasingDirection.InOut
				poseMap[partName] = pose
			end

			local roots = buildPoseHierarchy(poseMap, parentMap)
			for i = 1, #roots do
				kf:AddPose(roots[i])
			end
			kf.Parent = kfSeq
			finalKeyframeCount = finalKeyframeCount + 1
		end
	else
		local frameMap = {}
		local sortedFrames = {}
		for _, list in pairs(parsedTracks) do
			for i = 1, #list do
				local item = list[i]
				if not frameMap[item.frame] then
					frameMap[item.frame] = {}
					table.insert(sortedFrames, item.frame)
				end
			end
		end
		for partName, list in pairs(parsedTracks) do
			for i = 1, #list do
				local item = list[i]
				frameMap[item.frame][partName] = item
			end
		end
		table.sort(sortedFrames)

		if #sortedFrames > 900 then
			reportUnsupported("HighKeyframeCount")
		end

		for idx = 1, #sortedFrames do
			if idx > 1 and idx % 60 == 0 then
				task.wait()
			end
			local f = sortedFrames[idx]
			local t = f / fps
			local kf = Instance.new("Keyframe")
			kf.Name = "KF_" .. tostring(f)
			kf.Time = t

			local poseMap = {}
			for partName, item in pairs(frameMap[f]) do
				local pose = Instance.new("Pose")
				pose.Name = partName
				pose.CFrame = item.cf
				pose.Weight = 1
				pose.EasingStyle = SUPPORTED_EASING[item.easing] or Enum.PoseEasingStyle.Linear
				pose.EasingDirection = SUPPORTED_DIRECTION[item.dir] or Enum.PoseEasingDirection.InOut
				poseMap[partName] = pose
			end

			local roots = buildPoseHierarchy(poseMap, parentMap)
			for i = 1, #roots do
				kf:AddPose(roots[i])
			end
			kf.Parent = kfSeq
			finalKeyframeCount = finalKeyframeCount + 1
		end
	end

	kfSeq.Parent = Workspace.CurrentCamera

	return {
		keyframeSequence = kfSeq,
		projectName = projectName,
		rigKind = rigKind,
		rigName = primaryRig.name or rigKind,
		rigBody = primaryRig.body,
		fps = fps,
		endFrame = maxFrame,
		duration = totalTime,
		loop = (data.loop == true),
		baked = needsBake,
		finalKeyframeCount = finalKeyframeCount,
		warnings = warnings,
		parsedTracks = parsedTracks
	}
end

local function hexToColor3(hex, fallback)
	if type(hex) ~= "string" then
		return fallback
	end
	local clean = string.gsub(hex, "#", "")
	if #clean ~= 6 then
		return fallback
	end
	local r = tonumber(string.sub(clean, 1, 2), 16)
	local g = tonumber(string.sub(clean, 3, 4), 16)
	local b = tonumber(string.sub(clean, 5, 6), 16)
	if r and g and b then
		return Color3.fromRGB(r, g, b)
	end
	return fallback
end

local function makeRigPart(name, size, color, parent)
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.Color = color
	p.Material = Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Anchored = true
	p.CanCollide = false
	p.Parent = parent
	return p
end

local function makeJoint(name, p0, p1, c0, c1, chain)
	local m = Instance.new("Motor6D")
	m.Name = name
	m.Part0 = p0
	m.Part1 = p1
	m.C0 = c0
	m.C1 = c1
	m.Parent = p0
	p1.CFrame = p0.CFrame * c0 * c1:Inverse()
	table.insert(chain, {
		partName = p1.Name,
		part0 = p0,
		part1 = p1,
		joint = m,
		c0 = c0,
		c1Inv = c1:Inverse()
	})
	return m
end

local function buildPreviewRig(rigKind, bodyJson)
	local colors = {}
	local assets = {}
	if type(bodyJson) == "string" and #bodyJson > 0 then
		local ok, parsed = pcall(function()
			return HttpService:JSONDecode(bodyJson)
		end)
		if ok and type(parsed) == "table" then
			if type(parsed.colors) == "table" then
				colors = parsed.colors
			end
			if type(parsed.assets) == "table" then
				assets = parsed.assets
			end
		end
	end

	local cHead = hexToColor3(colors.Head, Color3.fromRGB(245, 205, 48))
	local cTorso = hexToColor3(colors.Torso, Color3.fromRGB(82, 124, 174))
	local cLArm = hexToColor3(colors.LeftArm, Color3.fromRGB(245, 205, 48))
	local cRArm = hexToColor3(colors.RightArm, Color3.fromRGB(245, 205, 48))
	local cLLeg = hexToColor3(colors.LeftLeg, Color3.fromRGB(91, 154, 76))
	local cRLeg = hexToColor3(colors.RightLeg, Color3.fromRGB(91, 154, 76))

	local model = Instance.new("Model")
	model.Name = "PreviewRig"
	local fkChain = {}

	local hrp = makeRigPart("HumanoidRootPart", Vector3.new(2, 2, 1), Color3.fromRGB(163, 162, 165), model)
	hrp.Transparency = 1
	hrp.CFrame = CFrame.new(0, 0, 0)
	model.PrimaryPart = hrp

	local headPart
	if rigKind == "R15" then
		local lowerTorso = makeRigPart("LowerTorso", Vector3.new(2, 0.8, 1), cTorso, model)
		local upperTorso = makeRigPart("UpperTorso", Vector3.new(2, 1.2, 1), cTorso, model)
		headPart = makeRigPart("Head", Vector3.new(2, 1, 1), cHead, model)

		local lUA = makeRigPart("LeftUpperArm", Vector3.new(1, 1, 1), cLArm, model)
		local lLA = makeRigPart("LeftLowerArm", Vector3.new(1, 0.7, 1), cLArm, model)
		local lH = makeRigPart("LeftHand", Vector3.new(1, 0.3, 1), cLArm, model)

		local rUA = makeRigPart("RightUpperArm", Vector3.new(1, 1, 1), cRArm, model)
		local rLA = makeRigPart("RightLowerArm", Vector3.new(1, 0.7, 1), cRArm, model)
		local rH = makeRigPart("RightHand", Vector3.new(1, 0.3, 1), cRArm, model)

		local lUL = makeRigPart("LeftUpperLeg", Vector3.new(1, 1, 1), cLLeg, model)
		local lLL = makeRigPart("LeftLowerLeg", Vector3.new(1, 0.7, 1), cLLeg, model)
		local lF = makeRigPart("LeftFoot", Vector3.new(1, 0.3, 1), cLLeg, model)

		local rUL = makeRigPart("RightUpperLeg", Vector3.new(1, 1, 1), cRLeg, model)
		local rLL = makeRigPart("RightLowerLeg", Vector3.new(1, 0.7, 1), cRLeg, model)
		local rF = makeRigPart("RightFoot", Vector3.new(1, 0.3, 1), cRLeg, model)

		makeJoint("Root", hrp, lowerTorso, CFrame.new(0, -0.4, 0), CFrame.new(0, 0, 0), fkChain)
		makeJoint("Waist", lowerTorso, upperTorso, CFrame.new(0, 0.4, 0), CFrame.new(0, -0.6, 0), fkChain)
		makeJoint("Neck", upperTorso, headPart, CFrame.new(0, 0.6, 0), CFrame.new(0, -0.5, 0), fkChain)

		makeJoint("LeftShoulder", upperTorso, lUA, CFrame.new(-1.5, 0.4, 0), CFrame.new(0, 0.4, 0), fkChain)
		makeJoint("LeftElbow", lUA, lLA, CFrame.new(0, -0.5, 0), CFrame.new(0, 0.35, 0), fkChain)
		makeJoint("LeftWrist", lLA, lH, CFrame.new(0, -0.35, 0), CFrame.new(0, 0.15, 0), fkChain)

		makeJoint("RightShoulder", upperTorso, rUA, CFrame.new(1.5, 0.4, 0), CFrame.new(0, 0.4, 0), fkChain)
		makeJoint("RightElbow", rUA, rLA, CFrame.new(0, -0.5, 0), CFrame.new(0, 0.35, 0), fkChain)
		makeJoint("RightWrist", rLA, rH, CFrame.new(0, -0.35, 0), CFrame.new(0, 0.15, 0), fkChain)

		makeJoint("LeftHip", lowerTorso, lUL, CFrame.new(-0.5, -0.4, 0), CFrame.new(0, 0.5, 0), fkChain)
		makeJoint("LeftKnee", lUL, lLL, CFrame.new(0, -0.5, 0), CFrame.new(0, 0.35, 0), fkChain)
		makeJoint("LeftAnkle", lLL, lF, CFrame.new(0, -0.35, 0), CFrame.new(0, 0.15, 0), fkChain)

		makeJoint("RightHip", lowerTorso, rUL, CFrame.new(0.5, -0.4, 0), CFrame.new(0, 0.5, 0), fkChain)
		makeJoint("RightKnee", rUL, rLL, CFrame.new(0, -0.5, 0), CFrame.new(0, 0.35, 0), fkChain)
		makeJoint("RightAnkle", rLL, rF, CFrame.new(0, -0.35, 0), CFrame.new(0, 0.15, 0), fkChain)
	else
		local torso = makeRigPart("Torso", Vector3.new(2, 2, 1), cTorso, model)
		headPart = makeRigPart("Head", Vector3.new(2, 1, 1), cHead, model)
		local lArm = makeRigPart("Left Arm", Vector3.new(1, 2, 1), cLArm, model)
		local rArm = makeRigPart("Right Arm", Vector3.new(1, 2, 1), cRArm, model)
		local lLeg = makeRigPart("Left Leg", Vector3.new(1, 2, 1), cLLeg, model)
		local rLeg = makeRigPart("Right Leg", Vector3.new(1, 2, 1), cRLeg, model)

		local rootRot = CFrame.Angles(-math.pi / 2, 0, math.pi)
		local leftRot = CFrame.Angles(0, -math.pi / 2, 0)
		local rightRot = CFrame.Angles(0, math.pi / 2, 0)

		makeJoint("RootJoint", hrp, torso, CFrame.new(0, 0, 0) * rootRot, CFrame.new(0, 0, 0) * rootRot, fkChain)
		makeJoint("Neck", torso, headPart, CFrame.new(0, 1, 0) * rootRot, CFrame.new(0, -0.5, 0) * rootRot, fkChain)
		makeJoint("Left Shoulder", torso, lArm, CFrame.new(-1, 0.5, 0) * leftRot, CFrame.new(0.5, 0.5, 0) * leftRot, fkChain)
		makeJoint("Right Shoulder", torso, rArm, CFrame.new(1, 0.5, 0) * rightRot, CFrame.new(-0.5, 0.5, 0) * rightRot, fkChain)
		makeJoint("Left Hip", torso, lLeg, CFrame.new(-1, -1, 0) * leftRot, CFrame.new(-0.5, 1, 0) * leftRot, fkChain)
		makeJoint("Right Hip", torso, rLeg, CFrame.new(1, -1, 0) * rightRot, CFrame.new(0.5, 1, 0) * rightRot, fkChain)
	end

	local headMesh = Instance.new("SpecialMesh")
	headMesh.MeshType = Enum.MeshType.Head
	headMesh.Scale = Vector3.new(1.25, 1.25, 1.25)
	headMesh.Parent = headPart

	local faceDecal = Instance.new("Decal")
	faceDecal.Name = "face"
	faceDecal.Face = Enum.NormalId.Front
	faceDecal.Texture = "rbxasset://textures/face.png"
	faceDecal.Parent = headPart

	local humanoid = Instance.new("Humanoid")
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	if rigKind == "R15" then
		humanoid.RigType = Enum.HumanoidRigType.R15
	else
		humanoid.RigType = Enum.HumanoidRigType.R6
	end
	humanoid.Parent = model

	local bodyColors = Instance.new("BodyColors")
	bodyColors.HeadColor3 = cHead
	bodyColors.TorsoColor3 = cTorso
	bodyColors.LeftArmColor3 = cLArm
	bodyColors.RightArmColor3 = cRArm
	bodyColors.LeftLegColor3 = cLLeg
	bodyColors.RightLegColor3 = cRLeg
	bodyColors.Parent = model

	if assets.Shirt then
		local shirt = Instance.new("Shirt")
		shirt.ShirtTemplate = "rbxassetid://" .. tostring(assets.Shirt)
		shirt.Parent = model
	end
	if assets.Pants then
		local pants = Instance.new("Pants")
		pants.PantsTemplate = "rbxassetid://" .. tostring(assets.Pants)
		pants.Parent = model
	end

	return model, hrp, fkChain
end

local COL_BG_DARK = Color3.fromRGB(30, 33, 39)
local COL_BG_MID = Color3.fromRGB(42, 46, 54)
local COL_BG_INPUT = Color3.fromRGB(22, 24, 29)
local COL_BORDER = Color3.fromRGB(72, 79, 92)
local COL_BLUE = Color3.fromRGB(45, 125, 225)
local COL_BLUE_HOVER = Color3.fromRGB(64, 142, 240)
local COL_TEXT = Color3.fromRGB(235, 239, 245)
local COL_TEXT_MUTED = Color3.fromRGB(162, 170, 184)
local COL_WARN = Color3.fromRGB(235, 180, 70)

local existingGui = playerGui:FindFirstChild("Eclipse2SL_UI")
if existingGui then
	existingGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "Eclipse2SL_UI"
screenGui.ResetOnSpawn = false
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = playerGui

local topBar = Instance.new("Frame")
topBar.Name = "TopRightDecoderBar"
topBar.AnchorPoint = Vector2.new(1, 0)
topBar.Position = UDim2.new(1, -10, 0, 10)
topBar.Size = UDim2.new(0, 270, 0, 34)
topBar.BackgroundColor3 = COL_BG_DARK
topBar.BorderSizePixel = 0
topBar.BorderColor3 = COL_BORDER
topBar.Parent = screenGui

local inputBox = Instance.new("TextBox")
inputBox.Name = "EncodedInput"
inputBox.Position = UDim2.new(0, 4, 0, 4)
inputBox.Size = UDim2.new(1, -78, 1, -8)
inputBox.BackgroundColor3 = COL_BG_INPUT
inputBox.BorderSizePixel = 0
inputBox.BorderColor3 = COL_BORDER
inputBox.TextColor3 = COL_TEXT
inputBox.PlaceholderText = "Paste EA1-... string"
inputBox.PlaceholderColor3 = COL_TEXT_MUTED
inputBox.Text = ""
inputBox.ClearTextOnFocus = false
inputBox.TextXAlignment = Enum.TextXAlignment.Left
inputBox.TextTruncate = Enum.TextTruncate.AtEnd
inputBox.Font = Enum.Font.Code
inputBox.TextSize = 12
inputBox.Parent = topBar

local submitBtn = Instance.new("TextButton")
submitBtn.Name = "SubmitButton"
submitBtn.AnchorPoint = Vector2.new(1, 0)
submitBtn.Position = UDim2.new(1, -4, 0, 4)
submitBtn.Size = UDim2.new(0, 66, 1, -8)
submitBtn.BackgroundColor3 = COL_BLUE
submitBtn.BorderSizePixel = 0
submitBtn.Text = "Submit"
submitBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
submitBtn.Font = Enum.Font.GothamBold
submitBtn.TextSize = 12
submitBtn.AutoButtonColor = false
submitBtn.Parent = topBar

submitBtn.MouseEnter:Connect(function()
	TweenService:Create(submitBtn, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		BackgroundColor3 = COL_BLUE_HOVER
	}):Play()
end)

submitBtn.MouseLeave:Connect(function()
	TweenService:Create(submitBtn, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		BackgroundColor3 = COL_BLUE
	}):Play()
end)

inputBox.Focused:Connect(function()
	TweenService:Create(inputBox, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		BorderColor3 = COL_BLUE
	}):Play()
end)

inputBox.FocusLost:Connect(function()
	TweenService:Create(inputBox, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		BorderColor3 = COL_BORDER
	}):Play()
end)

local previewFrame = Instance.new("Frame")
previewFrame.Name = "PreviewWindow"
previewFrame.AnchorPoint = Vector2.new(0.5, 0.5)
previewFrame.Position = UDim2.new(0.5, 0, 0.5, 0)
previewFrame.Size = UDim2.new(0.9, 0, 0.44, 0)
previewFrame.BackgroundColor3 = COL_BG_DARK
previewFrame.BorderSizePixel = 0
previewFrame.BorderColor3 = COL_BLUE
previewFrame.Visible = false
previewFrame.ClipsDescendants = true
previewFrame.Parent = screenGui

local previewConstraint = Instance.new("UISizeConstraint")
previewConstraint.MinSize = Vector2.new(270, 170)
previewConstraint.MaxSize = Vector2.new(420, 230)
previewConstraint.Parent = previewFrame

local previewScale = Instance.new("UIScale")
previewScale.Scale = 0.85
previewScale.Parent = previewFrame

local headerBar = Instance.new("Frame")
headerBar.Name = "Header"
headerBar.Size = UDim2.new(1, 0, 0, 26)
headerBar.BackgroundColor3 = COL_BG_MID
headerBar.BorderSizePixel = 0
headerBar.Parent = previewFrame

local accentStrip = Instance.new("Frame")
accentStrip.Name = "AccentStrip"
accentStrip.Size = UDim2.new(1, 0, 0, 2)
accentStrip.Position = UDim2.new(0, 0, 1, -2)
accentStrip.BackgroundColor3 = COL_BLUE
accentStrip.BorderSizePixel = 0
accentStrip.Parent = headerBar

local headerTitle = Instance.new("TextLabel")
headerTitle.Name = "Title"
headerTitle.Position = UDim2.new(0, 8, 0, 0)
headerTitle.Size = UDim2.new(1, -36, 1, -2)
headerTitle.BackgroundTransparency = 1
headerTitle.Text = "Eclipse2SL Preview"
headerTitle.TextColor3 = COL_TEXT
headerTitle.TextXAlignment = Enum.TextXAlignment.Left
headerTitle.Font = Enum.Font.GothamBold
headerTitle.TextSize = 12
headerTitle.Parent = headerBar

local closeBtn = Instance.new("TextButton")
closeBtn.Name = "CloseButton"
closeBtn.AnchorPoint = Vector2.new(1, 0)
closeBtn.Position = UDim2.new(1, 0, 0, 0)
closeBtn.Size = UDim2.new(0, 26, 1, -2)
closeBtn.BackgroundColor3 = COL_BLUE
closeBtn.BorderSizePixel = 0
closeBtn.Text = "X"
closeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
closeBtn.Font = Enum.Font.GothamBold
closeBtn.TextSize = 11
closeBtn.AutoButtonColor = false
closeBtn.Parent = headerBar

local bodyArea = Instance.new("Frame")
bodyArea.Name = "Body"
bodyArea.Position = UDim2.new(0, 0, 0, 26)
bodyArea.Size = UDim2.new(1, 0, 1, -26)
bodyArea.BackgroundTransparency = 1
bodyArea.Parent = previewFrame

local viewportFrame = Instance.new("ViewportFrame")
viewportFrame.Name = "RigViewport"
viewportFrame.Position = UDim2.new(0, 6, 0, 6)
viewportFrame.Size = UDim2.new(0.42, -9, 1, -12)
viewportFrame.BackgroundColor3 = COL_BG_INPUT
viewportFrame.BorderSizePixel = 0
viewportFrame.BorderColor3 = COL_BORDER
viewportFrame.Ambient = Color3.fromRGB(175, 185, 200)
viewportFrame.LightColor = Color3.fromRGB(255, 255, 255)
viewportFrame.LightDirection = Vector3.new(-1, -1, -1)
viewportFrame.Active = true
viewportFrame.Parent = bodyArea

local orbitHint = Instance.new("TextLabel")
orbitHint.Name = "OrbitHint"
orbitHint.AnchorPoint = Vector2.new(0.5, 1)
orbitHint.Position = UDim2.new(0.5, 0, 1, -2)
orbitHint.Size = UDim2.new(1, -6, 0, 14)
orbitHint.BackgroundTransparency = 1
orbitHint.Text = "Drag to orbit"
orbitHint.TextColor3 = COL_TEXT_MUTED
orbitHint.Font = Enum.Font.Gotham
orbitHint.TextSize = 9
orbitHint.Parent = viewportFrame

local worldModel = Instance.new("WorldModel")
worldModel.Parent = viewportFrame

local vpCamera = Instance.new("Camera")
vpCamera.FieldOfView = 42
vpCamera.Parent = viewportFrame
viewportFrame.CurrentCamera = vpCamera

local orbitYaw = math.rad(180)
local orbitPitch = math.rad(12)
local orbitDist = 6.2
local orbitTarget = Vector3.new(0, 0.2, 0)
local isDraggingOrbit = false
local lastDragPos = nil

local function updateOrbitCamera()
	local cp = math.cos(orbitPitch)
	local offset = Vector3.new(
		math.sin(orbitYaw) * cp * orbitDist,
		math.sin(orbitPitch) * orbitDist,
		math.cos(orbitYaw) * cp * orbitDist
	)
	vpCamera.CFrame = CFrame.lookAt(orbitTarget + offset, orbitTarget)
end
updateOrbitCamera()

viewportFrame.InputBegan:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.MouseButton2
		or input.UserInputType == Enum.UserInputType.Touch then
		isDraggingOrbit = true
		lastDragPos = input.Position
	end
end)

UserInputService.InputChanged:Connect(function(input)
	if isDraggingOrbit and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
		if lastDragPos then
			local delta = input.Position - lastDragPos
			orbitYaw = orbitYaw - delta.X * 0.012
			orbitPitch = math.clamp(orbitPitch + delta.Y * 0.012, math.rad(-75), math.rad(75))
		end
		lastDragPos = input.Position
	elseif input.UserInputType == Enum.UserInputType.MouseWheel then
		local mousePos = UserInputService:GetMouseLocation()
		local vpPos = viewportFrame.AbsolutePosition
		local vpSize = viewportFrame.AbsoluteSize
		if mousePos.X >= vpPos.X and mousePos.X <= vpPos.X + vpSize.X
			and mousePos.Y >= vpPos.Y and mousePos.Y <= vpPos.Y + vpSize.Y then
			orbitDist = math.clamp(orbitDist - input.Position.Z * 0.6, 3.2, 12.0)
		end
	end
end)

UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.MouseButton2
		or input.UserInputType == Enum.UserInputType.Touch then
		isDraggingOrbit = false
		lastDragPos = nil
	end
end)

local infoPanel = Instance.new("Frame")
infoPanel.Name = "InfoPanel"
infoPanel.Position = UDim2.new(0.42, 3, 0, 6)
infoPanel.Size = UDim2.new(0.58, -9, 1, -12)
infoPanel.BackgroundColor3 = COL_BG_MID
infoPanel.BorderSizePixel = 0
infoPanel.BorderColor3 = COL_BORDER
infoPanel.Parent = bodyArea

local infoTitle = Instance.new("TextLabel")
infoTitle.Name = "ProjectTitle"
infoTitle.Position = UDim2.new(0, 7, 0, 5)
infoTitle.Size = UDim2.new(1, -14, 0, 16)
infoTitle.BackgroundTransparency = 1
infoTitle.Text = "Project"
infoTitle.TextColor3 = COL_BLUE_HOVER
infoTitle.TextXAlignment = Enum.TextXAlignment.Left
infoTitle.TextTruncate = Enum.TextTruncate.AtEnd
infoTitle.Font = Enum.Font.GothamBold
infoTitle.TextSize = 12
infoTitle.Parent = infoPanel

local infoDetails = Instance.new("TextLabel")
infoDetails.Name = "Details"
infoDetails.Position = UDim2.new(0, 7, 0, 23)
infoDetails.Size = UDim2.new(1, -14, 1, -56)
infoDetails.BackgroundTransparency = 1
infoDetails.Text = ""
infoDetails.TextColor3 = COL_TEXT
infoDetails.TextXAlignment = Enum.TextXAlignment.Left
infoDetails.TextYAlignment = Enum.TextYAlignment.Top
infoDetails.TextWrapped = true
infoDetails.Font = Enum.Font.Gotham
infoDetails.TextSize = 10
infoDetails.Parent = infoPanel

local infoCredits = Instance.new("TextLabel")
infoCredits.Name = "Credits"
infoCredits.AnchorPoint = Vector2.new(0, 1)
infoCredits.Position = UDim2.new(0, 7, 1, -4)
infoCredits.Size = UDim2.new(1, -14, 0, 28)
infoCredits.BackgroundTransparency = 1
infoCredits.Text = "Created by Axos Stuff for AFMv2 and SL"
infoCredits.TextColor3 = COL_TEXT_MUTED
infoCredits.TextXAlignment = Enum.TextXAlignment.Left
infoCredits.TextYAlignment = Enum.TextYAlignment.Bottom
infoCredits.TextWrapped = true
infoCredits.Font = Enum.Font.Gotham
infoCredits.TextSize = 9
infoCredits.Parent = infoPanel

local activeAnimConn = nil
local activeRigModel = nil

local function stopPreviewAnimation()
	if activeAnimConn then
		activeAnimConn:Disconnect()
		activeAnimConn = nil
	end
	if activeRigModel then
		activeRigModel:Destroy()
		activeRigModel = nil
	end
end

local function closePreviewWindow()
	stopPreviewAnimation()
	local tw = TweenService:Create(previewScale, TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
		Scale = 0.85
	})
	tw:Play()
	tw.Completed:Connect(function()
		if previewScale.Scale <= 0.86 then
			previewFrame.Visible = false
		end
	end)
end

closeBtn.MouseButton1Click:Connect(closePreviewWindow)

local function sampleTrackCFrame(list, curFrame)
	if not list or #list == 0 then
		return CFrame.new()
	end
	if #list == 1 or curFrame <= list[1].frame then
		return list[1].cf
	end
	if curFrame >= list[#list].frame then
		return list[#list].cf
	end
	local k0 = list[1]
	local k1 = list[#list]
	for i = 1, #list - 1 do
		if curFrame >= list[i].frame and curFrame <= list[i + 1].frame then
			k0 = list[i]
			k1 = list[i + 1]
			break
		end
	end
	local span = k1.frame - k0.frame
	local u = 0
	if span > 0 then
		u = (curFrame - k0.frame) / span
	end
	local alpha = evalEasingAlpha(k0.easing, k0.dir, k0.bezier, u)
	return k0.cf:Lerp(k1.cf, alpha)
end

local function showPreviewWindow(result)
	stopPreviewAnimation()

	orbitYaw = math.rad(180)
	orbitPitch = math.rad(12)
	orbitDist = 6.2
	updateOrbitCamera()

	local rigModel, hrp, fkChain = buildPreviewRig(result.rigKind, result.rigBody)
	rigModel.Parent = worldModel
	activeRigModel = rigModel

	local detailsLines = {
		"Rig: " .. result.rigName .. " (" .. result.rigKind .. ")",
		"FPS: " .. tostring(result.fps) .. " | Duration: " .. string.format("%.2fs", result.duration),
		"Loop: " .. tostring(result.loop) .. " | Keyframes: " .. tostring(result.finalKeyframeCount)
	}
	if result.baked then
		table.insert(detailsLines, "Easing: Bezier/Custom (Baked 60fps)")
	else
		table.insert(detailsLines, "Easing: Native KeyframeSequence")
	end
	table.insert(detailsLines, "Parent: workspace.CurrentCamera")
	if #result.warnings > 0 then
		table.insert(detailsLines, "Warn: " .. result.warnings[1])
		infoDetails.TextColor3 = COL_WARN
	else
		infoDetails.TextColor3 = COL_TEXT
	end

	infoTitle.Text = result.projectName
	infoDetails.Text = table.concat(detailsLines, "\n")

	previewScale.Scale = 0.85
	previewFrame.Visible = true
	TweenService:Create(previewScale, TweenInfo.new(0.24, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Scale = 1
	}):Play()

	local elapsed = 0
	local totalDuration = math.max(0.05, result.duration)
	local fps = result.fps
	local tracks = result.parsedTracks

	activeAnimConn = RunService.RenderStepped:Connect(function(dt)
		if not previewFrame.Visible then
			return
		end
		updateOrbitCamera()

		elapsed = elapsed + dt
		if result.loop then
			elapsed = elapsed % totalDuration
		elseif elapsed > totalDuration then
			elapsed = totalDuration
		end
		local curFrame = elapsed * fps

		local rootTrack = tracks["HumanoidRootPart"]
		if rootTrack then
			hrp.CFrame = sampleTrackCFrame(rootTrack, curFrame)
		else
			hrp.CFrame = CFrame.new(0, 0, 0)
		end

		for i = 1, #fkChain do
			local link = fkChain[i]
			local transform = sampleTrackCFrame(tracks[link.partName], curFrame)
			link.joint.Transform = transform
			link.part1.CFrame = link.part0.CFrame * link.c0 * transform * link.c1Inv
		end
	end)
end

local isBusy = false

local function handleSubmit()
	if isBusy then
		return
	end
	local rawText = inputBox.Text
	if not rawText or string.gsub(rawText, "%s+", "") == "" then
		return
	end
	isBusy = true

	TweenService:Create(submitBtn, TweenInfo.new(0.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		BackgroundColor3 = Color3.fromRGB(32, 92, 170)
	}):Play()

	local ok, resultOrErr = pcall(function()
		local data = parseEclipseProject(rawText)
		return buildKeyframeSequence(data)
	end)

	TweenService:Create(submitBtn, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		BackgroundColor3 = COL_BLUE
	}):Play()

	if ok then
		showPreviewWindow(resultOrErr)
	else
		warn("Eclipse2SL Decode Error: " .. tostring(resultOrErr))
	end

	isBusy = false
end

submitBtn.MouseButton1Click:Connect(handleSubmit)

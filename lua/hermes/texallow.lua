-- hermes.texallow — the only TeX that reaches tectonic.
--
-- TeX can read and write files and, with the wrong primitives, run commands. A
-- deny-list cannot stop that: `\i^^6eput` reaches \input without the text
-- `\input` ever appearing. So the rule is an allowlist of math commands, and any
-- control word, control symbol or environment not listed is refused. Raw `^^`,
-- `$`, `%` and `#` are refused outright. The sandbox in typeset.lua is the second
-- line; this is the first.
--
-- check(src) -> true, or false and the reason. Pure Lua, no requires.

local M = {}

local WORDS = [[
alpha beta gamma delta epsilon varepsilon zeta eta theta vartheta iota kappa
lambda mu nu xi pi varpi rho varrho sigma varsigma tau upsilon phi varphi chi
psi omega Gamma Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega
partial nabla infty aleph hbar ell Re Im wp emptyset varnothing forall exists
nexists neg lnot prime imath jmath angle measuredangle triangle square Box
diamond therefore because
sum prod coprod int oint iint iiint lim limsup liminf sup inf max min arg det
ker dim exp log ln lg sin cos tan cot sec csc arcsin arccos arctan sinh cosh
tanh coth operatorname argmax argmin limits nolimits
bigcup bigcap bigvee bigwedge bigoplus bigotimes bigodot biguplus bigsqcup
pm mp times div cdot ast star circ bullet cap cup uplus sqcap sqcup vee wedge
setminus oplus ominus otimes odot oslash dagger ddagger amalg
leq geq le ge neq ne approx equiv sim simeq cong propto ll gg in notin ni
subset supset subseteq supseteq subsetneq supsetneq sqsubseteq sqsupseteq
perp parallel mid nmid models vdash dashv prec succ preceq succeq doteq colon
to rightarrow leftarrow leftrightarrow Rightarrow Leftarrow Leftrightarrow
mapsto longrightarrow longleftarrow Longrightarrow Longleftarrow
Longleftrightarrow iff implies impliedby uparrow downarrow Uparrow Downarrow
hookrightarrow hookleftarrow rightharpoonup rightharpoondown leftharpoonup
leftharpoondown nearrow nwarrow searrow swarrow xrightarrow xleftarrow
left right big Big bigg Bigg bigl bigm bigr Bigl Bigm Bigr biggl biggm biggr
Biggl Biggm Biggr langle rangle lfloor rfloor lceil rceil vert Vert lvert
rvert lVert rVert lbrace rbrace lbrack rbrack
frac dfrac tfrac cfrac binom dbinom tbinom sqrt root over atop choose
hat widehat bar overline underline tilde widetilde vec overrightarrow
overleftarrow dot ddot dddot check breve acute grave mathring overbrace
underbrace overset underset stackrel
mathrm mathit mathbf mathsf mathtt mathcal mathscr mathfrak mathbb mathnormal
boldsymbol bm mathbin mathrel mathop mathord mathpunct mathinner mathchoice
text textnormal textrm textit textbf textsf texttt textup textsc mbox
boxed tag nonumber displaystyle textstyle scriptstyle scriptscriptstyle
quad qquad enspace thinspace medspace thickspace negthinspace not
ldots cdots vdots ddots dots dotsc dotsb dotsm
phantom vphantom hphantom smash substack begin end
top bot Pr bmod pmod leqslant geqslant triangleq approxeq ncong
]]

-- Control symbols: a backslash followed by one of these (no letters).
local SYMBOLS = {
  ["\\"] = true, [","] = true, [";"] = true, [":"] = true, ["!"] = true,
  [" "] = true, ["{"] = true, ["}"] = true, ["|"] = true, ["&"] = true, ["_"] = true,
}

-- Environments allowed inside a formula, via \begin{...} / \end{...}.
local ENVS = {}
for e in ([[
aligned gathered split cases rcases matrix pmatrix bmatrix vmatrix Vmatrix
smallmatrix array align gather equation multline alignat
align* gather* equation* multline* alignat*
]]):gmatch("%S+") do
  ENVS[e] = true
end

local WORD_SET = {}
for w in WORDS:gmatch("%S+") do
  WORD_SET[w] = true
end

-- Characters that could end the math block, comment out the rest of the line
-- or reach the TeX-level machinery. `^^` is the notation that spells a name.
local FORBIDDEN_TEXT = { { "^^", "^^ notation" }, { "$", "$" }, { "%", "%" }, { "#", "#" } }

--- Check a formula. Returns true, or false and a short reason.
function M.check(src)
  for _, f in ipairs(FORBIDDEN_TEXT) do
    if src:find(f[1], 1, true) then
      return false, "contains " .. f[2]
    end
  end
  local i, n = 1, #src
  while i <= n do
    if src:sub(i, i) ~= "\\" then
      i = i + 1
    else
      local name = src:match("^%a+", i + 1)
      if name then
        if name == "begin" or name == "end" then
          local env = src:match("^{([%a%*]+)}", i + 1 + #name)
          if not env or not ENVS[env] then
            return false, "environment " .. tostring(env)
          end
          i = i + 1 + #name + #env + 2
        elseif WORD_SET[name] then
          i = i + 1 + #name
        else
          return false, "command \\" .. name
        end
      else
        local sym = src:sub(i + 1, i + 1)
        if sym == "" or not SYMBOLS[sym] then
          return false, "symbol \\" .. sym
        end
        i = i + 2
      end
    end
  end
  return true
end

return M

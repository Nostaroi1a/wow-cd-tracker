# Minimaler Parser fuer WoW-SavedVariables (Lua-Tabellenliterale).
# Unterstuetzt: Strings, Zahlen, true/false/nil, verschachtelte Tabellen,
# [key] = value, name = value, Positionswerte und -- Kommentare.
# Tabellen werden zu case-sensitiven Hashtables (Positionswerte: Int-Keys ab 1).

class LuaReader {
    [string]$s
    [int]$i = 0

    LuaReader([string]$text) { $this.s = $text }

    [void] Skip() {
        while ($this.i -lt $this.s.Length) {
            $c = $this.s[$this.i]
            if ([char]::IsWhiteSpace($c)) { $this.i++; continue }
            if ($c -eq '-' -and $this.i + 1 -lt $this.s.Length -and $this.s[$this.i + 1] -eq '-') {
                $nl = $this.s.IndexOf("`n", $this.i)
                $this.i = if ($nl -lt 0) { $this.s.Length } else { $nl + 1 }
                continue
            }
            break
        }
    }

    [char] Peek() {
        $this.Skip()
        if ($this.i -ge $this.s.Length) { return [char]0 }
        return $this.s[$this.i]
    }

    [void] Expect([char]$c) {
        if ($this.Peek() -ne $c) { throw "Lua-Parser: '$c' erwartet an Position $($this.i)" }
        $this.i++
    }

    [string] Ident() {
        $this.Skip()
        $m = [regex]::Match($this.s.Substring($this.i, [math]::Min(256, $this.s.Length - $this.i)), '^[A-Za-z_][A-Za-z0-9_]*')
        if (-not $m.Success) { throw "Lua-Parser: Bezeichner erwartet an Position $($this.i)" }
        $this.i += $m.Length
        return $m.Value
    }

    [object] Value() {
        $c = $this.Peek()
        if ($c -eq '{') { return $this.Table() }
        if ($c -eq '"' -or $c -eq "'") { return $this.Str() }
        $rest = $this.s.Substring($this.i, [math]::Min(64, $this.s.Length - $this.i))
        $m = [regex]::Match($rest, '^-?(0x[0-9A-Fa-f]+|\d+\.?\d*([eE][-+]?\d+)?|\.\d+([eE][-+]?\d+)?|inf|nan)')
        if ($m.Success) {
            $this.i += $m.Length
            $v = $m.Value
            if ($v -match '^-?0x') { return [double][Convert]::ToInt64(($v -replace '^-?0x', ''), 16) * $(if ($v.StartsWith('-')) { -1 } else { 1 }) }
            if ($v -match 'inf|nan') { return [double]::NaN }
            return [double]::Parse($v, [Globalization.CultureInfo]::InvariantCulture)
        }
        $id = $this.Ident()
        switch ($id) {
            'true'  { return $true }
            'false' { return $false }
            'nil'   { return $null }
        }
        throw "Lua-Parser: unerwarteter Wert '$id' an Position $($this.i)"
        return $null
    }

    [string] Str() {
        $q = $this.s[$this.i]; $this.i++
        $sb = New-Object System.Text.StringBuilder
        while ($this.i -lt $this.s.Length) {
            $c = $this.s[$this.i]; $this.i++
            if ($c -eq $q) { return $sb.ToString() }
            if ($c -eq '\') {
                $e = $this.s[$this.i]; $this.i++
                switch -CaseSensitive ($e) {
                    'n' { [void]$sb.Append("`n") }
                    't' { [void]$sb.Append("`t") }
                    'r' { [void]$sb.Append("`r") }
                    default {
                        if ([char]::IsDigit($e)) {
                            $m = [regex]::Match($this.s.Substring($this.i - 1, [math]::Min(3, $this.s.Length - $this.i + 1)), '^\d{1,3}')
                            [void]$sb.Append([char][int]$m.Value)
                            $this.i += $m.Length - 1
                        } else { [void]$sb.Append($e) }
                    }
                }
                continue
            }
            [void]$sb.Append($c)
        }
        throw 'Lua-Parser: String nicht abgeschlossen'
        return $null
    }

    [hashtable] Table() {
        $this.Expect('{')
        $t = New-Object System.Collections.Hashtable   # case-sensitiv
        $n = 1
        while ($true) {
            $c = $this.Peek()
            if ($c -eq '}') { $this.i++; break }
            if ($c -eq '[') {
                $this.i++
                $k = $this.Value()
                $this.Expect(']'); $this.Expect('=')
                if ($k -is [double] -and $k -eq [math]::Floor($k)) { $k = [int]$k }
                $t[$k] = $this.Value()
            } else {
                $save = $this.i
                $m = [regex]::Match($this.s.Substring($this.i, [math]::Min(256, $this.s.Length - $this.i)), '^[A-Za-z_][A-Za-z0-9_]*\s*=(?!=)')
                if ($m.Success -and $m.Value -notmatch '^(true|false|nil)\b') {
                    $k = $this.Ident(); $this.Expect('=')
                    $t[$k] = $this.Value()
                } else {
                    $this.i = $save
                    $t[$n] = $this.Value(); $n++
                }
            }
            $c = $this.Peek()
            if ($c -eq ',' -or $c -eq ';') { $this.i++ }
        }
        return $t
    }
}

function ConvertFrom-LuaSavedVariables([string]$text) {
    $r = [LuaReader]::new($text)
    $vars = New-Object System.Collections.Hashtable
    while ($r.Peek() -ne [char]0) {
        $name = $r.Ident()
        $r.Expect('=')
        $vars[$name] = $r.Value()
    }
    return $vars
}

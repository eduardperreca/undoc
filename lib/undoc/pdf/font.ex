defmodule Undoc.Pdf.Font do
  @moduledoc false
  # Turns the bytes of a string into `{text, width, space?}` glyphs, with the
  # width in thousandths of the font size.

  alias Undoc.Pdf.{Cff, Cid, Parser}

  # Glyph names of the printable ASCII and Latin-1 characters, in code order.
  @ascii ~w(space exclam quotedbl numbersign dollar percent ampersand quotesingle parenleft
            parenright asterisk plus comma hyphen period slash zero one two three four five six
            seven eight nine colon semicolon less equal greater question at) ++
           Enum.map(?A..?Z, &<<&1>>) ++
           ~w(bracketleft backslash bracketright asciicircum underscore grave) ++
           Enum.map(?a..?z, &<<&1>>) ++ ~w(braceleft bar braceright asciitilde)
  @latin1 ~w(nbspace exclamdown cent sterling currency yen brokenbar section dieresis copyright
             ordfeminine guillemotleft logicalnot sfthyphen registered macron degree plusminus
             twosuperior threesuperior acute mu paragraph periodcentered cedilla onesuperior
             ordmasculine guillemotright onequarter onehalf threequarters questiondown Agrave
             Aacute Acircumflex Atilde Adieresis Aring AE Ccedilla Egrave Eacute Ecircumflex
             Edieresis Igrave Iacute Icircumflex Idieresis Eth Ntilde Ograve Oacute Ocircumflex
             Otilde Odieresis multiply Oslash Ugrave Uacute Ucircumflex Udieresis Yacute Thorn
             germandbls agrave aacute acircumflex atilde adieresis aring ae ccedilla egrave
             eacute ecircumflex edieresis igrave iacute icircumflex idieresis eth ntilde ograve
             oacute ocircumflex otilde odieresis divide oslash ugrave uacute ucircumflex
             udieresis yacute thorn ydieresis)
  @more %{
    "quoteleft" => "‘",
    "quoteright" => "’",
    "quotedblleft" => "“",
    "quotedblright" => "”",
    "quotesinglbase" => "‚",
    "quotedblbase" => "„",
    "guilsinglleft" => "‹",
    "guilsinglright" => "›",
    "endash" => "–",
    "emdash" => "—",
    "minus" => "−",
    "bullet" => "•",
    "ellipsis" => "…",
    "dagger" => "†",
    "daggerdbl" => "‡",
    "perthousand" => "‰",
    "florin" => "ƒ",
    "fraction" => "⁄",
    "trademark" => "™",
    "Euro" => "€",
    "OE" => "Œ",
    "oe" => "œ",
    "Scaron" => "Š",
    "scaron" => "š",
    "Zcaron" => "Ž",
    "zcaron" => "ž",
    "Ydieresis" => "Ÿ",
    "Lslash" => "Ł",
    "lslash" => "ł",
    "dotlessi" => "ı",
    "circumflex" => "ˆ",
    "tilde" => "˜",
    "caron" => "ˇ",
    "breve" => "˘",
    "ring" => "˚",
    "ff" => "ff",
    "fi" => "fi",
    "fl" => "fl",
    "ffi" => "ffi",
    "ffl" => "ffl",
    "infinity" => "∞",
    "notequal" => "≠",
    "dotaccent" => "˙",
    "hungarumlaut" => "˝",
    "ogonek" => "˛",
    "dcroat" => "đ",
    "Dcroat" => "Đ",
    "Ohm" => "Ω",
    "increment" => "∆",
    "mu1" => "µ",
    "middot" => "·",
    "zerosuperior" => "⁰",
    "foursuperior" => "⁴",
    "fivesuperior" => "⁵",
    "sixsuperior" => "⁶",
    "sevensuperior" => "⁷",
    "eightsuperior" => "⁸",
    "ninesuperior" => "⁹",
    "checkmark" => "✓",
    "estimated" => "℮"
  }
  # "Tcommaaccent" is a T with this mark.
  @accents %{
    "grave" => 0x300,
    "acute" => 0x301,
    "circumflex" => 0x302,
    "tilde" => 0x303,
    "macron" => 0x304,
    "breve" => 0x306,
    "dotaccent" => 0x307,
    "dieresis" => 0x308,
    "ring" => 0x30A,
    "hungarumlaut" => 0x30B,
    "caron" => 0x30C,
    "commaaccent" => 0x327,
    "cedilla" => 0x327,
    "ogonek" => 0x328
  }
  @greek Enum.zip(
           ~w(alpha beta gamma delta epsilon epsilon1 zeta eta theta theta1 iota kappa lambda mu nu
              xi pi rho sigma sigma1 tau upsilon phi phi1 chi psi omega Gamma Delta Theta Lambda Xi
              Pi Sigma Upsilon Phi Psi Omega),
           ~w(α β γ δ ϵ ε ζ η θ ϑ ι κ λ μ ν ξ π ρ σ ς τ υ ϕ φ χ ψ ω Γ Δ Θ Λ Ξ Π Σ Υ Φ Ψ Ω)
         )
  @greek_text Enum.zip(
                ~w(Alpha Beta Epsilon Zeta Eta Iota Kappa Mu Nu Omicron Rho Tau Chi omicron
                   alphatonos epsilontonos etatonos iotatonos omicrontonos upsilontonos omegatonos
                   Alphatonos Epsilontonos Etatonos Iotatonos Omicrontonos Upsilontonos Omegatonos
                   iotadieresis upsilondieresis iotadieresistonos upsilondieresistonos Iotadieresis
                   Upsilondieresis),
                ~w(Α Β Ε Ζ Η Ι Κ Μ Ν Ο Ρ Τ Χ ο ά έ ή ί ό ύ ώ Ά Έ Ή Ί Ό Ύ Ώ ϊ ϋ ΐ ΰ Ϊ Ϋ)
              )
  # Adobe has numbers for the Cyrillic letters.
  @cyrillic Enum.zip(
              Enum.concat([10_017..10_062, 10_065..10_110, [10_145, 10_193, 61_352]]),
              ~w(А Б В Г Д Е Ё Ж З И Й К Л М Н О П Р С Т У Ф Х Ц Ч Ш Щ Ъ Ы Ь Э Ю Я
                 Ґ Ђ Ѓ Є Ѕ І Ї Ј Љ Њ Ћ Ќ Ў
                 а б в г д е ё ж з и й к л м н о п р с т у ф х ц ч ш щ ъ ы ь э ю я
                 ґ ђ ѓ є ѕ і ї ј љ њ ћ ќ ў Џ џ №)
            )
            |> Enum.map(fn {number, letter} -> {"afii#{number}", letter} end)
  @math Enum.zip(
          ~w(lessequal greaterequal arrowright arrowleft arrowboth arrowup arrowdown arrowdblright
             arrowdblleft arrowdblboth mapsto element existential universal union intersection
             logicaland logicalor similar similarequal equivalence approxequal propersubset
             reflexsubset propersuperset reflexsuperset emptyset partialdiff gradient nabla
             integral summation product radical proportional asteriskmath openbullet minusplus
             circleplus circlemultiply angbracketleft angbracketright lscript perpendicular
             negationslash prime aleph braceleft braceright bar bardbl
             summationtext summationdisplay producttext productdisplay integraltext
             integraldisplay),
          ~w(≤ ≥ → ← ↔ ↑ ↓ ⇒ ⇐ ⇔ ↦ ∈ ∃ ∀ ∪ ∩ ∧ ∨ ∼ ≃ ≡ ≈ ⊂ ⊆ ⊃ ⊇ ∅ ∂ ∇ ∇ ∫ ∑ ∏ √ ∝ ∗ ◦ ∓ ⊕ ⊗ ⟨ ⟩ ℓ ⊥
             ̸ ′ ℵ { } | ‖ ∑ ∑ ∏ ∏ ∫ ∫)
        )
  @glyphs Enum.zip(@ascii, Enum.map(32..126, &<<&1::utf8>>))
          |> Enum.concat(Enum.zip(@latin1, Enum.map(160..255, &<<&1::utf8>>)))
          |> Enum.concat(@greek)
          |> Enum.concat(@greek_text)
          |> Enum.concat(@cyrillic)
          |> Enum.concat(@math)
          |> Map.new()
          |> Map.merge(@more)

  # What Windows-1252 has where Latin-1 has control characters.
  @cp1252 Enum.zip(
            [128] ++ Enum.to_list(130..140) ++ [142] ++ Enum.to_list(145..156) ++ [158, 159],
            ~w(€ ‚ ƒ „ … † ‡ ˆ ‰ Š ‹ Œ Ž ‘ ’ “ ” • – — ˜ ™ š › œ ž Ÿ)
          )
  # The codes that Windows-1252 leaves empty are bullets.
  @winansi Map.new(Enum.concat(32..126, 160..255), &{&1, <<&1::utf8>>})
           |> Map.merge(Map.new([127, 129, 141, 143, 144, 157], &{&1, "•"}))
           |> Map.merge(Map.new(@cp1252))

  # Mac Roman and Adobe's StandardEncoding, from code 128 up. "." is unused.
  @macroman Map.merge(
              Map.new(32..126, &{&1, <<&1>>}),
              ~w(Ä Å Ç É Ñ Ö Ü á à â ä ã å ç é è ê ë í ì î ï ñ ó ò ô ö õ ú ù û ü † ° ¢ £ § • ¶ ß
                 ® © ™ ´ ¨ ≠ Æ Ø ∞ ± ≤ ≥ ¥ µ ∂ ∑ ∏ π ∫ ª º Ω æ ø ¿ ¡ ¬ √ ƒ ≈ ∆ « » … . À Ã Õ Œ œ
                 – — “ ” ‘ ’ ÷ ◊ ÿ Ÿ ⁄ € ‹ › fi fl ‡ · ‚ „ ‰ Â Ê Á Ë È Í Î Ï Ì Ó Ô . Ò Ú Û Ù ı)
              |> Enum.with_index(128)
              |> Map.new(fn {char, code} -> {code, if(char == ".", do: " ", else: char)} end)
            )
  @standard Map.new(32..126, &{&1, <<&1>>})
            |> Map.merge(%{39 => "’", 96 => "‘"})
            |> Map.merge(
              ~w(¡ ¢ £ ⁄ ¥ ƒ § ¤ ' “ « ‹ › fi fl . – † ‡ · . ¶ • ‚ „ ” » … ‰ . ¿)
              |> Enum.zip(161..191)
              |> Map.new(fn {char, code} -> {code, char} end)
              |> Map.drop([176, 181, 190])
            )
            |> Map.merge(%{193 => "`", 194 => "´", 195 => "ˆ", 196 => "˜", 197 => "¯"})
            |> Map.merge(%{198 => "˘", 199 => "˙", 200 => "¨", 202 => "˚", 203 => "¸"})
            |> Map.merge(%{205 => "˝", 206 => "˛", 207 => "ˇ", 227 => "ª", 235 => "º"})
            |> Map.merge(%{208 => "—", 225 => "Æ", 232 => "Ł", 233 => "Ø", 234 => "Œ"})
            |> Map.merge(%{
              241 => "æ",
              245 => "ı",
              248 => "ł",
              249 => "ø",
              250 => "œ",
              251 => "ß"
            })

  # The two standard fonts that have signs in place of letters. "_" is unused.
  signs = fn low, high ->
    Enum.zip(Enum.concat(33..126, 161..255), String.split(low) ++ String.split(high))
    |> Enum.reject(fn {code, char} -> char == "_" and code != 95 end)
    |> Map.new()
    |> Map.put(32, " ")
  end

  @symbol signs.(
            """
            ! ∀ # ∃ % & ∋ ( ) ∗ + , − . / 0 1 2 3 4 5 6 7 8 9 : ; < = > ? ≅ Α Β Χ Δ Ε Φ Γ Η Ι ϑ Κ Λ
            Μ Ν Ο Π Θ Ρ Σ Τ Υ ς Ω Ξ Ψ Ζ [ ∴ ] ⊥ _ _ α β χ δ ε φ γ η ι ϕ κ λ μ ν ο π θ ρ σ τ υ ϖ ω ξ ψ
            ζ { | } ∼
            """,
            """
            ϒ ′ ≤ ⁄ ∞ ƒ ♣ ♦ ♥ ♠ ↔ ← ↑ → ↓ ° ± ″ ≥ × ∝ ∂ • ÷ ≠ ≡ ≈ … _ _ ↵ ℵ ℑ ℜ ℘ ⊗ ⊕ ∅ ∩ ∪ ⊃ ⊇ ⊄ ⊂ ⊆
            ∈ ∉ ∠ ∇ ® © ™ ∏ √ ⋅ ¬ ∧ ∨ ⇔ ⇐ ⇑ ⇒ ⇓ ◊ 〈 ® © ™ ∑ _ _ _ _ _ _ _ _ _ _ _ 〉 ∫
            """
          )
  @dingbats signs.(
              """
              ✁ ✂ ✃ ✄ ☎ ✆ ✇ ✈ ✉ ☛ ☞ ✌ ✍ ✎ ✏ ✐ ✑ ✒ ✓ ✔ ✕ ✖ ✗ ✘ ✙ ✚ ✛ ✜ ✝ ✞ ✟ ✠ ✡ ✢ ✣ ✤ ✥ ✦ ✧ ★ ✩ ✪
              ✫ ✬ ✭ ✮ ✯ ✰ ✱ ✲ ✳ ✴ ✵ ✶ ✷ ✸ ✹ ✺ ✻ ✼ ✽ ✾ ✿ ❀ ❁ ❂ ❃ ❄ ❅ ❆ ❇ ❈ ❉ ❊ ❋ ● ❍ ■ ❏ ❐ ❑ ❒ ▲ ▼ ◆ ❖
              ◗ ❘ ❙ ❚ ❛ ❜ ❝ ❞
              """,
              """
              ❡ ❢ ❣ ❤ ❥ ❦ ❧ ♣ ♦ ♥ ♠ ① ② ③ ④ ⑤ ⑥ ⑦ ⑧ ⑨ ⑩ ❶ ❷ ❸ ❹ ❺ ❻ ❼ ❽ ❾ ❿ ➀ ➁ ➂ ➃ ➄ ➅ ➆ ➇ ➈ ➉ ➊
              ➋ ➌ ➍ ➎ ➏ ➐ ➑ ➒ ➓ ➔ → ↔ ↕ ➘ ➙ ➚ ➛ ➜ ➝ ➞ ➟ ➠ ➡ ➢ ➣ ➤ ➥ ➦ ➧ ➨ ➩ ➪ ➫ ➬ ➭ ➮ ➯ _ ➱ ➲ ➳ ➴ ➵ ➶
              ➷ ➸ ➹ ➺ ➻ ➼ ➽ ➾
              """
            )

  # Files may leave out the widths of the standard fonts. ASCII, in code order.
  @helvetica ~w(278 278 355 556 556 889 667 191 333 333 389 584 278 333 278 278 556 556 556 556
                556 556 556 556 556 556 278 278 584 584 584 556 1015 667 667 722 722 667 611 778
                722 278 500 667 556 833 722 778 667 778 722 667 611 722 667 944 667 667 611 278
                278 278 469 556 333 556 556 500 556 556 278 556 556 222 222 500 222 833 556 556
                556 556 333 500 278 556 500 722 500 500 500 334 260 334 584)
  @helvetica_bold ~w(278 333 474 556 556 889 722 238 333 333 389 584 278 333 278 278 556 556 556
                     556 556 556 556 556 556 556 333 333 584 584 584 611 975 722 722 722 722 667
                     611 778 722 278 556 722 611 833 722 778 667 778 722 667 611 722 667 944 667
                     667 611 333 278 333 584 556 333 556 611 556 611 556 333 611 611 278 278 556
                     278 889 611 611 611 611 389 556 333 611 556 778 556 556 500 389 280 389 584)
  @times ~w(250 333 408 500 500 833 778 180 333 333 500 564 250 333 250 278 500 500 500 500 500
            500 500 500 500 500 278 278 564 564 564 444 921 722 667 667 722 611 556 722 722 333
            389 722 611 889 722 722 556 722 667 556 611 722 722 944 722 722 611 333 278 333 469
            500 333 444 500 444 500 444 333 500 500 278 278 500 278 778 500 500 500 500 333 389
            278 500 500 722 500 500 444 480 200 480 541)
  @times_bold ~w(250 333 555 500 500 1000 833 278 333 333 500 570 250 333 250 278 500 500 500 500
                 500 500 500 500 500 500 333 333 570 570 570 500 930 722 667 722 722 667 611 778
                 778 389 500 778 667 944 722 778 611 778 722 556 667 722 722 1000 722 722 667 333
                 278 333 581 500 333 500 556 444 556 444 333 500 556 278 333 556 278 833 556 500
                 556 556 444 389 333 556 500 722 500 500 444 394 220 394 520)
  @metrics Map.new(
             [
               {:helvetica, @helvetica},
               {:helvetica_bold, @helvetica_bold},
               {:times, @times},
               {:times_bold, @times_bold}
             ],
             fn {name, widths} ->
               {name,
                widths
                |> Enum.map(&String.to_integer/1)
                |> Enum.with_index(32)
                |> Map.new(fn {width, code} -> {code, width} end)}
             end
           )

  # The glyphs of Zapf Dingbats have numbers for names: "a71" is a bullet.
  @dingbat_names Enum.concat([1..79, 81..112, 117..206])
                 |> Enum.map(&"a#{&1}")
                 |> Enum.zip(
                   ~w(✁ ✂ ✄ ☎ ✆ ✝ ✞ ✟ ✠ ✡ ☛ ☞ ✌ ✍ ✎ ✏ ✑ ✒ ✓ ✔ ✕ ✖ ✗ ✘ ✙ ✚ ✛ ✜ ✢ ✣ ✤ ✥ ✦ ✧ ★ ✩ ✪ ✫ ✬ ✭ ✮ ✯
                   ✰ ✱ ✲ ✳ ✴ ✵ ✶ ✷ ✸ ✹ ✺ ✻ ✼ ✽ ✾ ✿ ❀ ❁ ❂ ❃ ❄ ❅ ❆ ❇ ❈ ❉ ❊ ❋ ● ❍ ■ ❏ ❑ ▲ ▼ ◆ ❖ ◗ ❘ ❙ ❚ ❯
                   ❱ ❲ ❳ ❨ ❩ ❬ ❭ ❪ ❫ ❴ ❵ ❛ ❜ ❝ ❞ ❡ ❢ ❣ ❤ ✐ ❥ ❦ ❧ ♠ ♥ ♦ ♣ ✉ ✈ ✇ ① ② ③ ④ ⑤ ⑥ ⑦ ⑧ ⑨ ⑩ ❶ ❷
                   ❸ ❹ ❺ ❻ ❼ ❽ ❾ ❿ ➀ ➁ ➂ ➃ ➄ ➅ ➆ ➇ ➈ ➉ ➊ ➋ ➌ ➍ ➎ ➏ ➐ ➑ ➒ ➓ ➔ → ➣ ↔ ↕ ➙ ➛ ➜ ➝ ➞ ➟ ➠ ➡ ➢
                   ➤ ➥ ➦ ➧ ➨ ➩ ➫ ➭ ➯ ➲ ➳ ➵ ➸ ➺ ➻ ➼ ➽ ➾ ➚ ➪ ➶ ➹ ➘ ➴ ➷ ➬ ➮ ➱ ✃ ❐ ❒ ❮ ❰)
                 )
                 |> Map.new()

  # As many as two bytes can name. A range takes a few bytes to ask for all of them,
  # and a file can ask again and again.
  @max_codes 0x10000

  # `get` follows a reference, `decode` gives the bytes of a stream.
  def load(dict, get, decode) do
    cmap =
      case get.(dict["ToUnicode"]) do
        {:stream, _, _} = stream -> stream |> decode.() |> cmap()
        _ -> %{}
      end

    case dict["Subtype"] do
      {:name, "Type0"} ->
        descendant = dict["DescendantFonts"] |> get.() |> List.wrap() |> List.first() |> get.()
        widths = descendant["W"] |> get.() |> cid_widths(get, %{}, @max_codes)
        ordering = ordering(descendant, get)
        codec = dict["Encoding"] |> get.() |> encoding_name() |> Cid.codec(ordering)

        %{
          bytes: 2,
          codec: codec,
          chars: cmap,
          widths: widths(widths, codec, ordering),
          default: get.(descendant["DW"]) || 1000,
          bold?: bold?(dict["BaseFont"])
        }

      subtype ->
        encoding = get.(dict["Encoding"])
        # A map can leave codes out, and only the font file says what they are.
        own? = cmap == %{} or encoding == nil
        base = if own?, do: built_in(dict, get, decode), else: standard(dict)
        chars = encoding |> encoding(base, get) |> Map.merge(cmap, &either/3)
        {widths, default} = widths(dict, get)
        # A Type 3 font has its own scale, usually far from a thousandth.
        scale = if subtype == {:name, "Type3"}, do: type3_scale(dict, get), else: 1
        widths = Map.new(widths, fn {code, width} -> {code, width * scale} end)

        %{
          bytes: 1,
          codec: nil,
          chars: chars,
          widths: widths,
          default: default,
          bold?: bold?(dict["BaseFont"])
        }
    end
  end

  # The map of the file knows better than the names of the glyphs, but some give
  # the first letter alone for a ligature.
  defp either(_code, "f" <> _ = named, "f") when named in ~w(ff fi fl ffi ffl), do: named
  defp either(_code, _named, mapped), do: mapped

  # "Medi" is how the Times clone of LaTeX papers calls its bold, "CMBX" is
  # Computer Modern's.
  defp bold?({:name, name}), do: name =~ ~r/bold|black|heavy|medi\b|medi[A-Z]|cmbx/i
  defp bold?(_), do: false

  defp ordering(descendant, get) do
    with %{} = info <- get.(descendant["CIDSystemInfo"]),
         {:string, ordering} <- get.(info["Ordering"]) do
      ordering
    else
      _ -> nil
    end
  end

  defp encoding_name({:name, name}), do: name
  defp encoding_name(_), do: nil

  # Widths go by the number of a character, which is its code only in the first
  # case. In the others the text says which one it is.
  defp widths(widths, codec, _ordering) when codec == nil or is_tuple(codec), do: widths

  defp widths(widths, _codec, ordering),
    do: Map.new(widths, fn {cid, width} -> {Cid.text(ordering, cid), width} end)

  def glyphs(%{codec: codec} = font, bytes) when codec != nil do
    for {code, size, text} <- Cid.split(codec, bytes) do
      width = if is_tuple(codec), do: font.widths[code], else: font.widths[text]
      {Map.get(font.chars, code, text), width || font.default, size == 1 and code == 32}
    end
  end

  def glyphs(font, bytes) do
    size = font.bytes * 8

    for <<code::size(^size) <- bytes>> do
      text = Map.get(font.chars, code, "")
      {text, Map.get(font.widths, code, font.default), font.bytes == 1 and code == 32}
    end
  end

  # What a code draws in the font Symbol, where "m" is "μ", or nil. Word uses it too, and
  # adds 0xF000 to the code.
  def symbol(code) when code in 0xF020..0xF0FF, do: @symbol[code - 0xF000]
  def symbol(code), do: @symbol[code]

  defp type3_scale(dict, get) do
    case get.(dict["FontMatrix"]) do
      [a | _] when is_number(a) -> a * 1000
      _ -> 1
    end
  end

  # A font file says itself which glyph each code draws. LaTeX relies on this
  # for its symbols.
  defp built_in(dict, get, decode) do
    descriptor = get.(dict["FontDescriptor"]) || %{}

    pairs =
      case {get.(descriptor["FontFile"]), get.(descriptor["FontFile3"])} do
        {{:stream, _, _} = file, _} -> file |> decode.() |> type1_encoding()
        {_, {:stream, _, _} = file} -> file |> decode.() |> Cff.encoding()
        _ -> nil
      end

    if pairs in [nil, []],
      do: standard(dict),
      else: Map.new(pairs, fn {code, name} -> {code, glyph(name, code)} end)
  end

  defp standard(%{"BaseFont" => {:name, name}}) do
    cond do
      name =~ ~r/\A([A-Z]{6}\+)?symbol/i -> @symbol
      name =~ ~r/dingbats/i -> @dingbats
      true -> @standard
    end
  end

  defp standard(_dict), do: @standard

  # At the start of the file, before the encrypted part.
  defp type1_encoding(file) do
    [header | _] = :binary.split(file, "eexec")

    for [_, code, name] <- Regex.scan(~r/dup\s+(\d{1,3})\s*\/(\S+)\s+put/, header),
        do: {String.to_integer(code), name}
  end

  defp encoding({:name, "WinAnsiEncoding"}, _base, _get), do: @winansi
  defp encoding({:name, "MacRomanEncoding"}, _base, _get), do: @macroman

  defp encoding(%{} = dict, base, get) do
    differences = dict["Differences"] |> get.() |> List.wrap()

    {chars, _} =
      Enum.reduce(differences, {encoding(get.(dict["BaseEncoding"]), base, get), 0}, fn
        code, {chars, _} when is_integer(code) ->
          {chars, code}

        {:name, name}, {chars, code} ->
          sign = if base == @dingbats, do: @dingbat_names[name]
          {Map.put(chars, code, sign || glyph(name, code)), code + 1}

        _, acc ->
          acc
      end)

    chars
  end

  defp encoding(_, base, _get), do: base

  defp glyph(name, code) do
    # "a.sc" is a variant of "a", and "parenleftbig" of "parenleft".
    base = name |> String.split(".") |> hd() |> String.replace(~r/(?<=.)[bB]igg?\z/, "")

    cond do
      text = @glyphs[base] -> text
      # Fonts made by a program can name a glyph with the character itself: "1", ".".
      match?(<<_::utf8>>, name) -> name
      # Ligatures: "f_i"
      base =~ ~r/._./ -> base |> String.split("_") |> Enum.map_join(&glyph(&1, code))
      text = accented(base) || by_number(base) -> text
      # "a65" for code 65: a made-up name, but the code is the letter.
      name =~ ~r/\A[A-Za-z]#{code}\z/ and code in 33..126 -> <<code>>
      true -> ""
    end
  end

  defp accented(<<letter, accent::binary>>) when letter in ?A..?Z or letter in ?a..?z do
    if mark = @accents[accent], do: String.normalize(<<letter, mark::utf8>>, :nfc)
  end

  defp accented(_name), do: nil

  # "uni00E9", "uni00660069" for two characters, "u1F600"
  defp by_number("uni" <> hex) when byte_size(hex) >= 4 and rem(byte_size(hex), 4) == 0,
    do: characters(for <<code::binary-size(4) <- hex>>, do: code)

  defp by_number("u" <> hex) when byte_size(hex) in 4..6, do: characters([hex])
  defp by_number(_name), do: nil

  defp characters(codes) do
    codes = Enum.map(codes, &Integer.parse(&1, 16))

    with true <- Enum.all?(codes, &match?({_, ""}, &1)),
         text when is_binary(text) <-
           codes |> Enum.map(&elem(&1, 0)) |> :unicode.characters_to_binary() do
      text
    else
      _ -> nil
    end
  end

  defp widths(dict, get) do
    first = get.(dict["FirstChar"]) || 0

    case get.(dict["Widths"]) do
      [_ | _] = widths ->
        widths =
          for {w, i} <- Enum.with_index(widths, first), w = get.(w), is_number(w), do: {i, w}

        descriptor = get.(dict["FontDescriptor"]) || %{}
        {Map.new(widths), get.(descriptor["MissingWidth"]) || 0}

      _ ->
        standard_widths(dict["BaseFont"])
    end
  end

  defp standard_widths({:name, name}) do
    bold? = name =~ ~r/bold/i

    cond do
      name =~ ~r/courier/i -> {%{}, 600}
      name =~ ~r/times/i -> {@metrics[if(bold?, do: :times_bold, else: :times)], 500}
      true -> {@metrics[if(bold?, do: :helvetica_bold, else: :helvetica)], 556}
    end
  end

  defp standard_widths(_), do: {@metrics.helvetica, 556}

  # [first [w w w] first last w ...]
  defp cid_widths([first, second | rest], get, acc, left) do
    case {get.(second), rest} do
      {widths, _} when is_list(widths) ->
        acc = widths |> Enum.map(get) |> Enum.with_index(first) |> Enum.reduce(acc, &put_width/2)
        cid_widths(rest, get, acc, left)

      {last, [width | rest]} when is_integer(last) and (last - first) in 0..left//1 ->
        acc = Enum.reduce(first..last, acc, &Map.put(&2, &1, width))
        cid_widths(rest, get, acc, left - (last - first) - 1)

      _ ->
        acc
    end
  end

  defp cid_widths(_, _get, acc, _left), do: acc

  defp put_width({width, code}, acc), do: Map.put(acc, code, width)

  # A ToUnicode CMap, as %{code => text}.
  defp cmap(data) do
    data
    |> Parser.tokens()
    |> cmap([], [])
    |> Enum.reverse()
    |> Stream.flat_map(&pairs/1)
    |> Stream.take(@max_codes)
    |> Map.new()
  end

  defp cmap([{:op, "beginbfchar"} | rest], _, acc), do: cmap(rest, [], acc)
  defp cmap([{:op, "beginbfrange"} | rest], _, acc), do: cmap(rest, [], acc)

  defp cmap([{:op, "endbfchar"} | rest], args, acc), do: cmap(rest, [], groups(args, 2, acc))
  defp cmap([{:op, "endbfrange"} | rest], args, acc), do: cmap(rest, [], groups(args, 3, acc))

  defp cmap([token | rest], args, acc), do: cmap(rest, [token | args], acc)
  defp cmap([], _args, acc), do: acc

  defp groups(args, size, acc),
    do: args |> Enum.reverse() |> Enum.chunk_every(size, size, :discard) |> Enum.reverse(acc)

  defp pairs([{:string, code}, {:string, text}]),
    do: [{:binary.decode_unsigned(code), utf16(text)}]

  defp pairs([{:string, first}, {:string, last}, target]) do
    first = :binary.decode_unsigned(first)
    range(first..:binary.decode_unsigned(last)//1, target)
  end

  defp pairs(_junk), do: []

  defp range(codes, targets) when is_list(targets) do
    for {code, {:string, text}} <- Enum.zip(codes, targets), do: {code, utf16(text)}
  end

  # Only the last two bytes count up along the range.
  defp range(codes, {:string, text}) when byte_size(text) >= 2 do
    prefix = binary_part(text, 0, byte_size(text) - 2)
    <<start::16>> = binary_part(text, byte_size(text), -2)
    Stream.map(codes, &{&1, utf16(<<prefix::binary, start + &1 - codes.first::16>>)})
  end

  defp range(_codes, _target), do: []

  @ligatures %{"ﬀ" => "ff", "ﬁ" => "fi", "ﬂ" => "fl", "ﬃ" => "ffi", "ﬄ" => "ffl"}

  defp utf16(<<byte>>), do: <<byte::utf8>>

  defp utf16(bytes) do
    case :unicode.characters_to_binary(bytes, {:utf16, :big}) do
      <<0>> -> ""
      text when is_binary(text) -> Map.get(@ligatures, text, text)
      _ -> ""
    end
  end
end

defmodule Undoc.Eml do
  @moduledoc false
  # Email as it travels (RFC 5322 and MIME).

  alias Undoc.{Charset, Html, Text}

  # Parts inside parts. Real messages have three or four.
  @max_depth 20

  # The message as Markdown, and its attachments as {name, data}.
  def read(binary, opts) do
    {headers, body} = binary |> String.replace("\r\n", "\n") |> split()
    {texts, files} = part(headers, body, opts, 0)

    fields =
      for {label, name} <- [{"From", "from"}, {"To", "to"}, {"Cc", "cc"}, {"Date", "date"}],
          do: {label, words(headers[name] || "", opts)}

    subject = words(headers["subject"] || "", opts)
    {render(subject, fields, Enum.join(texts, "\n\n"), files), files}
  end

  # {the subject, who sent it, when}, as the message has them.
  def headers(binary, opts) do
    {headers, _body} = binary |> String.replace("\r\n", "\n") |> split()

    [subject, from, date] =
      for name <- ~w(subject from date), do: words(headers[name] || "", opts)

    {subject, from, date}
  end

  # The same layout for Outlook messages.
  def render(subject, fields, body, files) do
    fields = fields ++ [{"Attachments", Enum.map_join(files, ", ", &elem(&1, 0))}]
    fields = for {label, value} <- fields, value != "", do: "**#{label}:** #{value}"
    heading = if subject == "", do: "", else: "# " <> subject

    [heading, Enum.join(fields, "\n"), String.trim(body)]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  # Whether a text starts like a message that went through a mail server.
  def message?(text) do
    [head | _] = text |> String.replace("\r\n", "\n") |> :binary.split("\n\n")

    head =~ ~r/\A(From .*\n)?([!-9;-~]+:.*(\n[ \t].*)*(\n|\z))++\z/ and
      head =~ ~r/^(From|Subject):/mi and head =~ ~r/^(Message-ID|MIME-Version|Received):/mi
  end

  # A part that has no headers starts with an empty line.
  defp split("\n" <> body), do: {%{}, body}

  defp split(text) do
    {head, body} =
      case :binary.split(text, "\n\n") do
        [head, body] -> {head, body}
        [head] -> {head, ""}
      end

    # Long headers go on in lines that start with a space. The first of two wins.
    headers =
      for line <-
            head |> String.replace(~r/\n[ \t]+/, " ") |> String.split("\n") |> Enum.reverse(),
          [name, value] <- [:binary.split(line, ":")],
          into: %{},
          do: {name |> String.trim() |> String.downcase(), String.trim(value)}

    {headers, body}
  end

  # {the texts to read, the attachments}
  defp part(_headers, _body, _opts, depth) when depth > @max_depth, do: {[], []}

  defp part(headers, body, opts, depth) do
    {type, params} = value(Map.get(headers, "content-type", "text/plain"), opts)
    {disposition, more} = value(Map.get(headers, "content-disposition", ""), opts)
    name = more["filename"] || params["name"]

    cond do
      String.starts_with?(type, "multipart/") and is_map_key(params, "boundary") ->
        body
        |> parts(params["boundary"])
        |> Enum.map(&(&1 |> split() |> part(opts, depth)))
        |> pick(type)

      name || type == "message/rfc822" || disposition == "attachment" ->
        {[], attachment(name, type, headers, body, opts)}

      true ->
        {body_text(type, headers, body, params, opts), []}
    end
  end

  defp part({headers, body}, opts, depth), do: part(headers, body, opts, depth + 1)

  defp body_text(type, headers, body, params, opts) when type in ["text/plain", "text/html"],
    do: [headers |> data(body) |> text(type, params, opts)]

  # Signatures and the like.
  defp body_text(_type, _headers, _body, _params, _opts), do: []

  defp attachment(nil, "message/rfc822", headers, body, opts) do
    {inner, _} = split(body)
    [{words(inner["subject"] || "message", opts) <> ".eml", data(headers, body)}]
  end

  # Pictures that the HTML version shows, such as logos, are left out.
  defp attachment(name, type, headers, body, _opts) do
    shown? = String.starts_with?(type, "image/") and is_map_key(headers, "content-id")
    attached? = String.starts_with?(headers["content-disposition"] || "", "attachment")
    if shown? and not attached?, do: [], else: [{name || "attachment", data(headers, body)}]
  end

  # The versions of an alternative go from the plainest to the richest. The first
  # that says something is the one made to be read as text.
  defp pick(parts, "multipart/alternative") do
    texts = Enum.map(parts, &elem(&1, 0))
    said = Enum.find(texts, [], fn texts -> Enum.any?(texts, &(String.trim(&1) != "")) end)
    {said, Enum.flat_map(parts, &elem(&1, 1))}
  end

  defp pick(parts, _type),
    do: {Enum.flat_map(parts, &elem(&1, 0)), Enum.flat_map(parts, &elem(&1, 1))}

  defp parts(body, boundary) do
    line = "^--" <> Regex.escape(boundary)
    [body | _] = Regex.split(Regex.compile!(line <> "--[ \\t]*$", "m"), body, parts: 2)
    [_preamble | parts] = Regex.split(Regex.compile!(line <> "[ \\t]*\\n", "m"), body)
    parts
  end

  defp data(headers, body) do
    case headers |> Map.get("content-transfer-encoding", "") |> String.downcase() do
      "base64" -> base64(body)
      "quoted-printable" -> quoted(body)
      _ -> body
    end
  end

  # What can't be in it is skipped, and data cut short gives what is there.
  defp base64(text) do
    text =
      for <<c <- text>>, c in ?A..?Z or c in ?a..?z or c in ?0..?9 or c in ~c"+/",
        into: "",
        do: <<c>>

    whole = byte_size(text) - if(rem(byte_size(text), 4) == 1, do: 1, else: 0)
    text |> binary_part(0, whole) |> Base.decode64!(padding: false)
  end

  defp quoted(text), do: text |> String.replace(~r/=[ \t]*\n/, "") |> unhex("=")

  defp unhex(text, mark) do
    Regex.replace(~r/#{mark}([0-9A-Fa-f]{2})/, text, fn _, hex ->
      Base.decode16!(hex, case: :mixed)
    end)
  end

  defp text(bytes, type, params, opts) do
    text = charset(bytes, params["charset"], opts)

    cond do
      type == "text/html" ->
        Html.convert(text, [])

      # Lines that end in a space go on in the next one, but for "-- ", which
      # comes before a signature.
      String.downcase(params["format"] || "") == "flowed" ->
        String.replace(text, ~r/(?<!^--) \n(?![>\n])/m, " ")

      true ->
        text
    end
  end

  # Mail says its charset, and is sometimes wrong when it says Unicode or ASCII.
  defp charset(bytes, label, opts) do
    case Charset.name(label) do
      name when name in [nil, "utf8", "windows1252"] -> Text.decode(bytes, opts)
      name -> Charset.decode(bytes, name)
    end
  end

  # {"text/plain", %{"charset" => "utf-8"}} from the value of a header.
  defp value(header, opts) do
    [main | _] = String.split(header, ";", parts: 2)

    params =
      ~r/;\s*([^\s=;]+)\s*=\s*("(?:[^"\\]|\\.)*"|[^;]*)/
      |> Regex.scan(header, capture: :all_but_first)
      |> Enum.map(fn [name, value] -> {String.downcase(name), unquote_value(value)} end)

    {main |> String.trim() |> String.downcase(), join_params(params, opts)}
  end

  defp unquote_value("\"" <> _ = value),
    do: value |> String.slice(1..-2//1) |> String.replace(~r/\\(.)/, "\\1")

  defp unquote_value(value), do: String.trim(value)

  # Long names come in pieces, "filename*0*", "filename*1*", and a "*" at the end
  # means that the value is escaped, with the charset before the first one.
  defp join_params(params, opts) do
    params
    |> Enum.group_by(fn {name, _} -> name |> String.split("*") |> hd() end)
    |> Map.new(fn {base, pieces} -> {base, join_param(base, pieces, opts)} end)
  end

  defp join_param(base, pieces, opts) do
    case List.keyfind(pieces, base <> "*", 0) || List.keyfind(pieces, base, 0) do
      {^base, plain} -> words(plain, opts)
      nil -> pieces |> Enum.sort_by(&number(elem(&1, 0))) |> extended(opts)
      extended -> extended([extended], opts)
    end
  end

  defp number(name) do
    case Regex.run(~r/\*(\d+)/, name) do
      [_, n] -> String.to_integer(n)
      nil -> 0
    end
  end

  defp extended([{name, value} | rest], opts) do
    {label, value} =
      case String.split(value, "'", parts: 3) do
        [label, _language, value] -> {label, value}
        _ -> {nil, value}
      end

    [{name, value} | rest]
    |> Enum.map_join(fn {name, value} ->
      if String.ends_with?(name, "*"), do: unhex(value, "%"), else: value
    end)
    |> charset(label, opts)
  end

  @word ~r/=\?([^?*\s]+)(?:\*[^?]*)?\?([bq])\?([^?]*)\?=/i

  # Encoded words: "=?utf-8?B?...?=". Those of one charset are put together before
  # they are read, since a character can be split between two.
  defp words(header, opts) do
    header
    |> Text.decode(opts)
    |> String.replace(~r/(?<=\?=)\s+(?==\?)/, "")
    |> then(&Regex.split(@word, &1, include_captures: true, trim: true))
    |> Enum.map(fn piece ->
      case Regex.run(@word, piece) do
        [^piece, label, kind, data] -> {String.downcase(label), word(String.downcase(kind), data)}
        _ -> {:plain, piece}
      end
    end)
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.map_join(fn [{label, _} | _] = pieces ->
      bytes = Enum.map_join(pieces, &elem(&1, 1))
      if label == :plain, do: bytes, else: charset(bytes, label, opts)
    end)
    |> String.split()
    |> Enum.join(" ")
  end

  defp word("b", data), do: base64(data)
  defp word("q", data), do: data |> String.replace("_", " ") |> unhex("=")
end

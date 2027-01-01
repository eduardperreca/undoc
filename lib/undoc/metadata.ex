defmodule Undoc.Metadata do
  @moduledoc false
  # What a file says of itself, for `Undoc.metadata/2`. Each format gives
  # `{title, author, created, modified}`, as text or as a date.

  import Undoc.Xml, only: [attr: 2, children: 2, child: 2, text_of: 1]
  alias Undoc.{Eml, Epub, Msg, Ole, Package, Pdf, Rtf, Text, Xml, Zip}
  alias Undoc.Pdf.Parser

  def read(format, binary, opts) do
    {title, author, created, modified} = fields(format, binary, opts)

    %{
      title: text(title),
      author: text(author),
      created_at: time(created),
      modified_at: time(modified)
    }
  end

  defp fields(:pdf, binary, opts) do
    {objects, trailers} = Parser.objects(binary, opts[:budget], opts[:password])
    get = &Parser.resolve(&1, objects)

    # An update adds a trailer at the end.
    info = trailers |> Enum.reverse() |> Enum.find_value(%{}, &dictionary(get.(&1["Info"])))

    [title, author, created, modified] =
      for key <- ~w(Title Author CreationDate ModDate) do
        case get.(info[key]) do
          {:string, bytes} -> pdf_text(bytes)
          _ -> nil
        end
      end

    info = [text(title), text(author), pdf_time(created), pdf_time(modified)]

    # Newer files can have only XMP, and others have there what is missing.
    if nil in info do
      xmp = objects |> Pdf.root(trailers, get) |> xmp(opts[:budget], get)
      info |> Enum.zip_with(xmp, &(&1 || &2)) |> List.to_tuple()
    else
      List.to_tuple(info)
    end
  end

  defp fields(format, binary, opts) when format in [:docx, :pptx, :xlsx] do
    zip = Zip.open(binary, opts[:budget])

    # Some programs give it a random name.
    name =
      Enum.find(Zip.names(zip), "", &(&1 == "docProps/core.xml" or Path.extname(&1) == ".psmdcp"))

    core = Package.xml(zip, name)
    {all(core, "title"), all(core, "creator"), all(core, "created"), all(core, "modified")}
  end

  defp fields(format, binary, opts) when format in [:odt, :ods, :odp] do
    meta = binary |> Zip.open(opts[:budget]) |> Package.xml("meta.xml") |> child("meta")
    author = all(meta, "initial-creator") || all(meta, "creator")
    {all(meta, "title"), author, all(meta, "creation-date"), all(meta, "date")}
  end

  defp fields(:epub, binary, opts) do
    {_path, opf} = binary |> Zip.open(opts[:budget]) |> Epub.opf()
    meta = child(opf, "metadata")

    modified =
      Enum.find(children(meta, "meta"), &(attr(&1, "property") == "dcterms:modified"))

    {all(meta, "title"), all(meta, "creator"), meta |> child("date") |> text_of(),
     text_of(modified)}
  end

  defp fields(:html, binary, opts) do
    {:ok, document} = binary |> Text.decode(opts) |> Floki.parse_document()

    content = fn selector ->
      document |> Floki.find("meta" <> selector) |> Floki.attribute("content") |> List.first()
    end

    # An SVG in the page can have titles too.
    title = document |> Floki.find("title") |> Enum.take(1) |> Floki.text()

    {title, content.("[name=author i]"), content.("[property='article:published_time']"),
     content.("[property='article:modified_time']")}
  end

  defp fields(:eml, binary, opts) do
    {subject, from, date} = Eml.headers(binary, opts)
    {subject, from, mail_time(date), nil}
  end

  defp fields(:msg, binary, opts) do
    {subject, from, date} = Msg.headers(binary, opts)
    {subject, from, date, nil}
  end

  defp fields(format, binary, opts) when format in [:doc, :xls] do
    case binary |> Ole.open() |> Ole.read(<<5, "SummaryInformation">>) do
      <<_::binary-44, at::little-32, _::binary>> = stream when at < byte_size(stream) ->
        set = binary_part(stream, at, byte_size(stream) - at)
        # The code page of the texts comes before them.
        charset = with n when is_integer(n) <- property(set, 1, nil), do: Undoc.Charset.name(n)
        read = &property(set, &1, charset || opts[:charset])
        {read.(2), read.(4), read.(12), read.(13)}

      _ ->
        {nil, nil, nil, nil}
    end
  end

  defp fields(:rtf, binary, opts), do: Rtf.info(binary, opts)

  # The others have no place for it.
  defp fields(_format, _binary, _opts), do: {nil, nil, nil, nil}

  # XML in a stream of the root. What is wrong with it is not wrong with the file.
  defp xmp(root, budget, get) do
    case get.(root["Metadata"]) do
      {:stream, _, _} = stream ->
        xml = stream |> Parser.decode(budget, get) |> Xml.parse(prefixes: true)
        about = for rdf <- rdf(xml), node <- children(rdf, "rdf:Description"), do: node
        time = fn names -> about |> property(names) |> xmp_time() end

        # The prefix was "xap" at first.
        [
          about |> items("dc:title") |> title(),
          about |> items("dc:creator") |> Enum.map_join(", ", &text_of/1) |> text(),
          time.(["xmp:CreateDate", "xap:CreateDate"]),
          time.(["xmp:ModifyDate", "xap:ModifyDate"])
        ]

      _ ->
        [nil, nil, nil, nil]
    end
  rescue
    error in Undoc.Error ->
      if match?({:malformed, _}, error.reason),
        do: [nil, nil, nil, nil],
        else: reraise(error, __STACKTRACE__)
  end

  defp rdf({"rdf:RDF", _, _} = rdf), do: [rdf]
  defp rdf(xml), do: children(xml, "rdf:RDF")

  # A property is an element, or an attribute for short.
  defp property(about, names) do
    Enum.find_value(about, fn node ->
      Enum.find_value(names, &(attr(node, &1) || text(text_of(child(node, &1)))))
    end)
  end

  # The values of a list, which has a type: rdf:Alt, rdf:Seq or rdf:Bag.
  defp items(about, name) do
    for node <- about,
        {_, _, lists} <- children(node, name),
        {_, _, _} = list <- lists,
        item <- children(list, "rdf:li"),
        text(text_of(item)) != nil,
        do: item
  end

  # It can be there in many languages.
  defp title(items) do
    item = Enum.find(items, List.first(items), &(attr(&1, "xml:lang") == "x-default"))
    text(text_of(item))
  end

  # "2024-01-31T09:30+01:00", where all that comes after the year can be missing: with no
  # marks it is the time of a PDF.
  defp xmp_time(nil), do: nil

  defp xmp_time(text) do
    [date | time] = text |> String.trim() |> String.split("T", parts: 2)
    time = time |> Enum.join() |> String.replace(~r/:|\.\d+/, "")
    pdf_time(String.replace(date, "-", "") <> time)
  end

  defp dictionary(%{} = dict), do: dict
  defp dictionary(_), do: nil

  # All the elements with a name: a book can have many authors.
  defp all(node, name) do
    case node
         |> children(name)
         |> Enum.map(&String.trim(text_of(&1)))
         |> Enum.reject(&(&1 == "")) do
      [] -> nil
      values -> Enum.join(values, ", ")
    end
  end

  # Text of one line, or nil.
  defp text(nil), do: nil

  defp text(text) do
    case text |> String.replace_invalid() |> String.replace(<<0>>, "") |> String.split() do
      [] -> nil
      words -> Enum.join(words, " ")
    end
  end

  # PDFDocEncoding from 0x80 to 0xA0, where it isn't Latin-1.
  @pdf_doc List.to_tuple(
             ~w(• † ‡ … — – ƒ ⁄ ‹ › − ‰ „ “ ” ‘ ’ ‚ ™ fi fl Ł Œ Š Ÿ Ž ı ł œ š ž) ++ ["", "€"]
           )

  defp pdf_text(<<0xFE, 0xFF, _::binary>> = bytes), do: Text.decode(bytes)
  defp pdf_text(<<0xFF, 0xFE, _::binary>> = bytes), do: Text.decode(bytes)
  defp pdf_text(<<0xEF, 0xBB, 0xBF, _::binary>> = bytes), do: Text.decode(bytes)

  # Many programs write UTF-8 without saying it, and other text is hardly ever valid.
  defp pdf_text(bytes) do
    if String.valid?(bytes),
      do: bytes,
      else: for(<<byte <- bytes>>, into: "", do: pdf_doc(byte))
  end

  defp pdf_doc(byte) when byte in 0x80..0xA0, do: elem(@pdf_doc, byte - 0x80)
  defp pdf_doc(byte), do: <<byte::utf8>>

  # "D:20240131093000+01'00'", where all that comes after the year can be missing.
  defp pdf_time(nil), do: nil

  defp pdf_time(text) do
    case Regex.run(
           ~r/\A\s*(?:D:)?(\d{4})(\d\d)?(\d\d)?(\d\d)?(\d\d)?(\d\d)?(?:([+-])(\d\d)'?(\d\d)?)?/,
           text
         ) do
      [_, year | rest] ->
        [month, day, hour, minute, second, sign, hours, minutes] =
          rest
          |> Enum.concat(List.duplicate("", 8))
          |> Enum.zip_with(~w(01 01 00 00 00 + 00 00), &if(&1 == "", do: &2, else: &1))

        "#{year}-#{month}-#{day}T#{hour}:#{minute}:#{second}#{sign}#{hours}:#{minutes}"

      nil ->
        nil
    end
  end

  @months ~w(jan feb mar apr may jun jul aug sep oct nov dec)

  # "Fri, 31 Jan 2024 09:30:00 +0100". Zones with a name are GMT, or out of use.
  defp mail_time(text) do
    with [_, day, month, year, hour, minute | rest] <-
           Regex.run(
             ~r/(\d{1,2}) ([a-z]{3})[a-z]* (\d{4}) (\d{1,2}):(\d\d)(?::(\d\d))?(?: ([+-]\d\d)(\d\d))?/i,
             text
           ),
         month when month != nil <- Enum.find_index(@months, &(&1 == String.downcase(month))) do
      # What is missing at the end is not in the list.
      {second, zone} = List.pop_at(rest, 0, "")
      second = if second == "", do: "00", else: second
      zone = if zone == [], do: "Z", else: Enum.join(zone, ":")
      "#{year}-#{two(month + 1)}-#{two(day)}T#{two(hour)}:#{minute}:#{second}#{zone}"
    else
      _ -> nil
    end
  end

  defp two(n), do: n |> to_string() |> String.pad_leading(2, "0")

  # A property of a set, by its number: a code page, a text or a time.
  defp property(<<_size::32, count::little-32, rest::binary>> = set, id, charset) do
    entries = binary_part(rest, 0, min(count * 8, byte_size(rest)))

    with [at | _] <- for(<<^id::little-32, at::little-32 <- entries>>, do: at),
         true <- at < byte_size(set) do
      case binary_part(set, at, byte_size(set) - at) do
        <<2::little-32, n::little-16, _::binary>> ->
          n

        <<30::little-32, n::little-32, text::binary-size(n), _::binary>> ->
          Text.decode(text, charset: charset)

        <<64::little-32, ticks::little-64, _::binary>> ->
          Ole.time(ticks)

        _ ->
          nil
      end
    else
      _ -> nil
    end
  end

  # In UTC, which is also what a time without a zone is taken for.
  defp time(nil), do: nil
  defp time(%NaiveDateTime{} = time), do: DateTime.from_naive!(time, "Etc/UTC")

  defp time(text) do
    text = String.trim(text)

    with {:error, _} <- DateTime.from_iso8601(text),
         {:error, _} <- NaiveDateTime.from_iso8601(text),
         {:error, _} <- Date.from_iso8601(text) do
      nil
    else
      {:ok, time, _offset} -> DateTime.truncate(time, :second)
      {:ok, %Date{} = date} -> DateTime.new!(date, ~T[00:00:00])
      {:ok, naive} -> naive |> NaiveDateTime.truncate(:second) |> time()
    end
  end
end

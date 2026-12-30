# Runs undoc on every file in FILES: mix run bench/convert.exs FILES OUT
[files, out] = System.argv()
out = Path.join(out, "undoc")
File.mkdir_p!(out)
IO.puts("undoc #{Application.spec(:undoc, :vsn)}")

for path <- Path.wildcard(Path.join(files, "*")) do
  name = Path.basename(path, Path.extname(path))
  {time, markdown} = :timer.tc(fn -> Undoc.convert_file!(path) end)
  IO.puts("#{name}\t#{Float.round(time / 1_000_000, 2)}")
  File.write!(Path.join(out, name <> ".md"), markdown)
end

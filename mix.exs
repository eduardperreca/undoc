defmodule Undoc.MixProject do
  use Mix.Project

  @version "0.3.0"
  @source_url "https://github.com/eduardperreca/undoc"

  def project do
    [
      app: :undoc,
      version: @version,
      elixir: "~> 1.18",
      deps: deps(),
      escript: [main_module: Undoc.CLI],
      dialyzer: [plt_local_path: "plts", plt_core_path: "plts"],
      description:
        "Convert PDF, Word, PowerPoint, Excel, EPUB, HTML and more to Markdown for LLMs. " <>
          "A pure Elixir port of Microsoft's MarkItDown: no Python, no NIFs.",
      package: [
        licenses: ["MIT"],
        links: %{"GitHub" => @source_url},
        files: ~w(lib mix.exs README.md LICENSE CHANGELOG.md .formatter.exs)
      ],
      docs: [
        main: "readme",
        extras: ["README.md", "CHANGELOG.md"],
        source_url: @source_url,
        source_ref: "v#{@version}"
      ]
    ]
  end

  def application, do: [extra_applications: [:crypto, :xmerl]]

  defp deps do
    [
      {:floki, "~> 0.36"},
      {:ex_doc, ">= 0.0.0", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}
    ]
  end
end

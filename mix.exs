defmodule EmailValidationPhoenix.MixProject do
  use Mix.Project

  @version "1.0.8"

  def project do
    [
      app: :email_validation_phoenix,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: false,
      deps: [{:email_validation_sdk, "~> 1.0"}],
      elixirc_paths: elixirc_paths(Mix.env()),
      description:
        "Check the email address of a Phoenix sign-up (an Ecto changeset) with the email-validation.org API.",
      package: package()
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      maintainers: ["email-validation.org <support@email-validation.org>"],
      links: %{"Documentation" => "https://email-validation.org/docs/guides/phoenix/", "Source" => "https://github.com/email-validation-dev/email-validation-phoenix"},
      files: ~w(lib mix.exs README.md CHANGELOG.md LICENSE .formatter.exs)
    ]
  end

  def application, do: [extra_applications: [:logger]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end

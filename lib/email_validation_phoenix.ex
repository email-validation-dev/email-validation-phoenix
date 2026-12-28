defmodule EmailValidationPhoenix do
  @moduledoc """
  Check the email address of a Phoenix sign-up (or any Ecto changeset) with the
  [email-validation.org](https://email-validation.org) API, built on the Elixir SDK (`EmailValidation`).

      # in your schema's changeset, on the path that saves (not on every phx-change)
      changeset
      |> Ecto.Changeset.validate_change(:email, EmailValidationPhoenix.validator())

  `validator/1` returns the function `Ecto.Changeset.validate_change/3` takes; the package itself needs neither Ecto
  nor Plug. `check/2` is the check on its own (a LiveView event, a controller, any server code).

  * Stops `invalid` and `disposable` by default (`:stop_on`); an `unknown` caused by
    our own timeout or error (reason `timeout` or `internal_error`) never stops anyone.
  * Fails open: when the check cannot finish (no key, timeout, network, our error, a 429 pause), the address goes
    through; `fail_open: false` adds the `unavailable` error instead.
  * One `POST /v1/validate`, never retried (the person is waiting, and a check that reached us may be charged).
  * Logs two things only, one line each when a checker is built: an `EV_REGION` that is set to anything but `us` or
    `eu`, and a key that cannot be used. Neither line, nor the outcome, holds the address or the key.
  """

  require Logger

  alias EmailValidationPhoenix.Outcome

  @version Mix.Project.config()[:version]
  @user_agent "email-validation-phoenix/#{@version}"

  @statuses ~w(valid invalid catch_all unknown disposable)
  @stoppable ~w(invalid disposable catch_all unknown)a
  @status_atoms Map.new(@statuses, &{&1, String.to_atom(&1)})
  @default_stop_on [:invalid, :disposable]
  @never_stop_reasons ~w(timeout internal_error)
  @unavailable ~w(no_key bad_region paused timeout network_error redirect api_error unexpected_response unexpected_error)a
  @default_pause_s 30
  @max_pause_s 300

  @messages %{
    invalid: "This address cannot receive email. Please check it for typos.",
    disposable: "Please use a permanent email address, not a disposable one.",
    catch_all: "We could not confirm that this address can receive email. Please use another address.",
    unknown: "We could not confirm that this address can receive email. Please try again or use another address.",
    refused: "Please use another email address.",
    unavailable: "We could not check this address right now. Please try again in a moment."
  }

  @enforce_keys [:client, :stop_on, :stop_on_remove, :fail_open, :api_timeout, :messages, :pause, :on_result]
  defstruct @enforce_keys

  @typedoc "A checker: build it once (`new/1` or `default/0`); it holds the client and the pause after a 429 or 503."
  @type t :: %__MODULE__{}

  @doc "The package's version, sent in the `User-Agent` header."
  @spec version() :: String.t()
  def version, do: @version

  @doc "The `User-Agent` every check sends."
  @spec user_agent() :: String.t()
  def user_agent, do: @user_agent

  @doc "The default sentences, by verdict (`:invalid`, `:disposable`, `:catch_all`, `:unknown`, `:refused`, `:unavailable`)."
  @spec messages() :: %{atom() => String.t()}
  def messages, do: @messages

  @doc """
  Builds a checker. Options:

    * `:api_key`: your key; default the `EV_API_KEY` environment variable, read now. Spaces and line
      breaks around it are left out. No key (`nil`, `""`, an unset variable, or one with a space inside): every check is `unchecked: :no_key` (and goes through unless `fail_open: false`).
    * `:region`: `:eu` sends checks to `https://api-eu.email-validation.org` (EU data residency, same key and
      credits); default `EV_REGION`, else `:us`. While `EV_REGION` is neither `us` nor `eu`, or blank, every check is
      `unchecked: :bad_region` (and goes through unless `fail_open: false`).
    * `:stop_on`: the statuses that stop, from `#{inspect(@stoppable)}`; default `#{inspect(@default_stop_on)}`.
    * `:stop_on_remove`: `true` also stops every other address our API answers the action `remove` for (a known spam
      trap is `valid` with `remove`), but never an `unknown`; the verdict is `:refused`. Default `false`.
    * `:fail_open`: default `true`.
    * `:timeout_ms`: how long a check may take, default 8000. `:api_timeout`: seconds our API may spend (5 to 15),
      default 5.
    * `:messages`: your own sentences, by verdict.
    * `:on_result`: a function called with each `EmailValidationPhoenix.Outcome` (opt-in; its errors are ignored).
    * `:transport`: for tests, an `EmailValidation.Transport` (passed to the SDK client).

  A wrong option raises `ArgumentError`.
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) when is_list(opts) do
    known =
      ~w(api_key region stop_on stop_on_remove fail_open timeout_ms api_timeout messages on_result transport)a

    case Keyword.keys(opts) -- known do
      [] -> :ok
      unknown -> raise ArgumentError, "unknown option(s): #{inspect(unknown)}"
    end

    stop_on = Keyword.get(opts, :stop_on, @default_stop_on)

    unless is_list(stop_on) and Enum.all?(stop_on, &(&1 in @stoppable)) do
      raise ArgumentError, "stop_on must be a list of #{inspect(@stoppable)} (valid always goes through)"
    end

    stop_on_remove = Keyword.get(opts, :stop_on_remove, false)
    unless is_boolean(stop_on_remove), do: raise(ArgumentError, "stop_on_remove must be true or false")

    fail_open = Keyword.get(opts, :fail_open, true)
    unless is_boolean(fail_open), do: raise(ArgumentError, "fail_open must be true or false")

    timeout_ms = Keyword.get(opts, :timeout_ms, 8000)

    unless is_integer(timeout_ms) and timeout_ms > 0,
      do: raise(ArgumentError, "timeout_ms must be a positive integer")

    api_timeout = Keyword.get(opts, :api_timeout, 5)

    unless is_integer(api_timeout) and api_timeout in 5..15,
      do: raise(ArgumentError, "api_timeout must be a whole number of seconds from 5 to 15")

    messages = Keyword.get(opts, :messages, %{})

    unless is_map(messages) and
             Enum.all?(messages, fn {k, v} -> Map.has_key?(@messages, k) and is_binary(v) and String.trim(v) != "" end) do
      raise ArgumentError, "messages must map #{inspect(Map.keys(@messages))} to non-empty strings"
    end

    on_result = Keyword.get(opts, :on_result)

    unless is_nil(on_result) or is_function(on_result, 1),
      do: raise(ArgumentError, "on_result must be a function of one argument")

    region = Keyword.get_lazy(opts, :region, fn -> region_from_env() end)

    if Keyword.has_key?(opts, :region) and region not in [:us, :eu],
      do: raise(ArgumentError, "region must be :us or :eu")

    %__MODULE__{
      client: client(api_key(opts), region, timeout_ms, Keyword.get(opts, :transport)),
      stop_on: Enum.uniq(stop_on),
      stop_on_remove: stop_on_remove,
      fail_open: fail_open,
      api_timeout: api_timeout,
      messages: Map.merge(@messages, messages),
      pause: pause(),
      on_result: on_result
    }
  end

  @doc """
  The app's checker, built once from `config :email_validation_phoenix, options: [...]` (the options of `new/1`)
  and kept for the life of the node, so a pause after a 429 is shared by every request.
  """
  @spec default() :: t()
  def default do
    case :persistent_term.get({__MODULE__, :default}, nil) do
      nil ->
        checker = new(Application.get_env(:email_validation_phoenix, :options, []))
        :persistent_term.put({__MODULE__, :default}, checker)
        checker

      checker ->
        checker
    end
  end

  @doc """
  The function `Ecto.Changeset.validate_change/3` takes: it checks the change and returns `[]`, or
  `[{field, {message, code: "email_<verdict>", validation: :email_validation}}]` for a stopped address. Ecto does not
  call it for a missing or `nil` change.
  """
  @spec validator(t()) :: (atom(), term() -> [{atom(), {String.t(), keyword()}}])
  def validator(checker \\ default())

  def validator(%__MODULE__{} = checker) do
    fn field, value ->
      case check(checker, value) do
        %Outcome{stop: true} = outcome ->
          [{field, changeset_error(checker, outcome)}]

        %Outcome{} ->
          []
      end
    end
  end

  def validator(_), do: raise(ArgumentError, "validator/1 takes a checker from new/1 or default/0")

  @doc "Checks one value (anything but an address is not sent) and decides. Never raises for a failed check."
  @spec check(t(), term()) :: Outcome.t()
  def check(%__MODULE__{} = checker, email) do
    outcome =
      try do
        decide_value(checker, email)
      rescue
        _ -> skipped(checker, :unexpected_error)
      catch
        # an exit or a throw (the SDK re-raises a transport's failure with its own kind)
        _, _ -> skipped(checker, :unexpected_error)
      end

    report(checker, outcome)
    outcome
  end

  # --- internals ----------------------------------------------------------------------------------------------

  # Ecto's error convention: a fixed sentence (so Gettext can translate it) and the values in the opts. The suggested
  # address goes in as `%{did_you_mean}`, never into the sentence itself (an address may hold `%{...}`).
  defp changeset_error(checker, %Outcome{verdict: verdict, code: code, did_you_mean: dym, message: message}) do
    keys = [code: code, validation: :email_validation]

    if (verdict == :invalid and dym) && checker.messages.invalid == @messages.invalid,
      do: {@messages.invalid <> " Did you mean %{did_you_mean}?", keys ++ [did_you_mean: dym]},
      else: {message, keys}
  end

  # The key, from the option or EV_API_KEY, without the spaces and line breaks around it. None (nil, "", an unset
  # variable), or one the SDK refuses (a space inside, a byte order mark), is "": the check is `unchecked: :no_key` and
  # never raises, because this runs in the customer's sign-up.
  defp api_key(opts) do
    case Keyword.get_lazy(opts, :api_key, fn -> System.get_env("EV_API_KEY") end) do
      nil -> ""
      key when is_binary(key) -> key |> String.trim() |> usable_key()
      _ -> raise ArgumentError, "api_key must be a string"
    end
  end

  defp usable_key(key) do
    _ = EmailValidation.Client.new(api_key: key)
    key
  rescue
    ArgumentError ->
      # set, but no key: everybody passes unchecked, so it is said. An empty one is no key at all, and says nothing
      if key != "",
        do: Logger.error("email-validation: not checked: the API key cannot be used. Set it again and restart the app.")

      ""
  end

  defp decide_value(checker, email) do
    cond do
      not is_binary(email) or String.trim(email) == "" -> skipped(checker, :no_email)
      not address?(email) -> skipped(checker, :malformed)
      is_nil(checker.client) -> skipped(checker, :no_key)
      checker.client == :bad_region -> skipped(checker, :bad_region)
      paused?(checker) -> skipped(checker, :paused)
      true -> call(checker, String.trim(email))
    end
  end

  @doc false
  def address?(value) when is_binary(value) do
    v = String.trim(value)
    String.length(v) <= 254 and Regex.match?(~r/\A[^\s@]+@[^\s@]+\.[^\s@.]{2,}\z/u, v)
  end

  def address?(_), do: false

  defp call(checker, email) do
    case EmailValidation.validate(checker.client, email, timeout: checker.api_timeout) do
      {:ok, %EmailValidation.ValidationResult{status: status} = result} when status in @statuses ->
        # never a value that quotes the key (a broken or hostile proxy): reason and request id only in our shapes
        key = key_of(checker)
        dym = result.did_you_mean

        decide(checker, %Outcome{
          checked: true,
          status: status,
          reason: reason_of(result.reason, key),
          action: reason_of(result.action, key),
          disposable: result.disposable == true,
          did_you_mean: if(address?(dym) and not shares_key?(dym, key), do: String.trim(dym)),
          request_id: request_id_of(result.request_id, key)
        })

      {:ok, _} ->
        skipped(checker, :unexpected_response)

      {:error, %EmailValidation.Error{} = error} ->
        failed(checker, error)
    end
  end

  defp failed(checker, %EmailValidation.Error{kind: :connection, code: "timeout"}), do: skipped(checker, :timeout)
  defp failed(checker, %EmailValidation.Error{kind: :connection}), do: skipped(checker, :network_error)
  defp failed(checker, %EmailValidation.Error{status: s}) when s in 300..399, do: skipped(checker, :redirect)

  defp failed(checker, %EmailValidation.Error{kind: :email_validation} = error),
    do: %{skipped(checker, :unexpected_response) | request_id: request_id_of(error.request_id, key_of(checker))}

  defp failed(checker, %EmailValidation.Error{status: status, code: code} = error) do
    if status in [429, 503] and code != "key_daily_cap" do
      seconds = min(error.retry_after || @default_pause_s, @max_pause_s)
      :atomics.put(checker.pause, 1, System.monotonic_time(:millisecond) + seconds * 1000)
    end

    key = key_of(checker)
    code = code_of(code, key)

    %{
      skipped(checker, :api_error)
      | error: %{code: code, http_status: status},
        request_id: request_id_of(error.request_id, key)
    }
  end

  # The key, from the SDK client's Authorization header (the checker itself never holds it, so inspect cannot show it).
  defp key_of(%__MODULE__{client: client}) do
    "Bearer " <> key = client.authorization.()
    key
  end

  # True when `text` holds 12 or more characters of the key in a row: such a value is never kept.
  defp shares_key?(text, key) when is_binary(text) and is_binary(key) do
    run = 12

    if String.length(key) < run,
      do: key != "" and String.contains?(text, key),
      else: Enum.any?(0..(String.length(key) - run), &String.contains?(text, String.slice(key, &1, run)))
  end

  # Our error code as sent (lowercase, digits, `_`), else unexpected_response.
  defp code_of(value, key) do
    if is_binary(value) and Regex.match?(~r/\A[a-z][a-z0-9_]{0,63}\z/, value) and not shares_key?(value, key),
      do: value,
      else: "unexpected_response"
  end

  # A request id of our shape (`req_` and 22 letters or digits), else nil.
  defp request_id_of(value, key) do
    if is_binary(value) and Regex.match?(~r/\Areq_[0-9A-Za-z]{22}\z/, value) and not shares_key?(value, key),
      do: value
  end

  # A reason or an action of our shape (lowercase and `_`), else nil.
  defp reason_of(value, key) do
    if is_binary(value) and Regex.match?(~r/\A[a-z_]{1,64}\z/, value) and not shares_key?(value, key), do: value
  end

  defp decide(checker, %Outcome{status: status, reason: reason} = outcome) do
    stoppable = Map.fetch!(@status_atoms, status)

    cond do
      status == "unknown" and reason in @never_stop_reasons ->
        outcome

      status != "valid" and stoppable in checker.stop_on ->
        stopped(checker, outcome, stoppable)

      outcome.disposable and :disposable in checker.stop_on ->
        stopped(checker, outcome, :disposable)

      checker.stop_on_remove and outcome.action == "remove" and status != "unknown" ->
        stopped(checker, outcome, :refused)

      true ->
        outcome
    end
  end

  defp skipped(checker, why) do
    outcome = %Outcome{unchecked: why}
    if not checker.fail_open and why in @unavailable, do: stopped(checker, outcome, :unavailable), else: outcome
  end

  defp stopped(checker, outcome, verdict) do
    message = checker.messages[verdict]

    message =
      if (verdict == :invalid and outcome.did_you_mean) && message == @messages.invalid,
        do: "#{message} Did you mean #{outcome.did_you_mean}?",
        else: message

    %{outcome | stop: true, verdict: verdict, code: "email_#{verdict}", message: message}
  end

  # Until when (monotonic milliseconds, which can be negative) no check is sent; it starts at the checker's creation.
  defp pause do
    ref = :atomics.new(1, signed: true)
    :atomics.put(ref, 1, System.monotonic_time(:millisecond))
    ref
  end

  defp paused?(checker), do: System.monotonic_time(:millisecond) < :atomics.get(checker.pause, 1)

  defp report(%__MODULE__{on_result: nil}, _outcome), do: :ok

  defp report(%__MODULE__{on_result: fun}, outcome) do
    fun.(outcome)
    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  # The region a setting names. Not set is :us; "us" and "eu" count in any case, with spaces around. nil for any other
  # value, a blank one too: then nothing is checked.
  defp ev_region(nil), do: :us

  defp ev_region(value) do
    case value |> String.trim() |> String.downcase() do
      "us" -> :us
      "eu" -> :eu
      _ -> nil
    end
  end

  defp region_from_env do
    case ev_region(System.get_env("EV_REGION")) do
      nil ->
        Logger.error("email-validation: not checked: EV_REGION is neither us nor eu.")
        :bad_region

      region ->
        region
    end
  end

  defp client("", _region, _timeout_ms, _transport), do: nil
  defp client(_api_key, :bad_region, _timeout_ms, _transport), do: :bad_region

  defp client(api_key, region, timeout_ms, transport) do
    base_url = if region == :eu, do: EmailValidation.eu_base_url(), else: EmailValidation.default_base_url()
    opts = [api_key: api_key, base_url: base_url, timeout: timeout_ms, max_retries: 0]
    opts = if transport, do: Keyword.put(opts, :transport, transport), else: opts
    %{EmailValidation.Client.new(opts) | user_agent: @user_agent}
  end
end

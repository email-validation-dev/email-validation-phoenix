# email-validation.org for Phoenix

Check the email address of a Phoenix sign-up (or any Ecto changeset) with the
[email-validation.org](https://email-validation.org) API, built on our Elixir SDK (`email_validation_sdk`). A stopped address becomes a
changeset error on its field, so Phoenix's own form components (`<.input field={@form[:email]} />`) show it, in a
controller and in LiveView alike.

- **Server only, no new dependency in your app beyond the SDK.** The package calls neither Ecto nor Plug: it hands
  `Ecto.Changeset.validate_change/3` the function it takes.
- **Fails open.** If our API cannot answer (no key, timeout, network, our error, a 429 pause), the address goes
  through. `fail_open: false` adds the `unavailable` error instead.
- **Stops `invalid` and `disposable` by default** (`:stop_on` changes it; an `unknown`
  caused by our own timeout or error never stops anyone). `stop_on_remove: true`, as in the quickstart, also stops
  every other address with the action `remove`, such as a known spam trap, which is `valid`.
- **Never retried, never logged.** One `POST /v1/validate` per check; the outcome holds neither the address nor the
  key (`did_you_mean`, a suggested correction, is an address: show it, do not log it).

## Install

```elixir
def deps do
  [
    {:email_validation_phoenix, "~> 1.0"}
  ]
end
```

It needs Elixir 1.18 or newer on Erlang/OTP 25 or newer.

## Quickstart

```elixir
# config/runtime.exs
config :email_validation_phoenix,
  options: [api_key: System.get_env("EV_API_KEY"), stop_on_remove: true]
```

```elixir
# lib/my_app/accounts/user.ex (phx.gen.auth 1.8: email_changeset/3 is what register_user/1 saves)
def email_changeset(user, attrs, opts \\ []) do
  user
  |> cast(attrs, [:email])
  |> validate_email(opts)
  |> maybe_check_deliverable(opts)
end

# Only on the path that saves: a LiveView's phx-change runs the changeset on every keystroke, and each check is a
# request (and a credit). register_user/1 passes check_deliverable: true, change_user_email/3 does not.
defp maybe_check_deliverable(changeset, opts) do
  if Keyword.get(opts, :check_deliverable, false) and changeset.valid? do
    validate_change(changeset, :email, EmailValidationPhoenix.validator())
  else
    changeset
  end
end
```

```elixir
# lib/my_app/accounts.ex
def register_user(attrs) do
  %User{}
  |> User.email_changeset(attrs, check_deliverable: true)
  |> Repo.insert()
end
```

The error is `{"Please use a permanent email address, not a disposable one.", code: "email_disposable",
validation: :email_validation}`; `code` is `email_invalid`, `email_disposable`, `email_catch_all`, `email_unknown`,
`email_refused` (only the action `remove`) or `email_unavailable`. Ecto does not call the validator when the field has
no change.

The check on its own (a LiveView event, a controller, an API):

```elixir
case EmailValidationPhoenix.check(EmailValidationPhoenix.default(), params["email"]) do
  %EmailValidationPhoenix.Outcome{stop: true, message: message} -> {:error, message}
  %EmailValidationPhoenix.Outcome{} -> :ok
end
```

Try it with the free test addresses on `sandbox.email-validation.org`: `disposable@sandbox.email-validation.org` and
`no_mailbox@sandbox.email-validation.org` are stopped, `accepted@sandbox.email-validation.org` goes through. Test
addresses cost nothing.

## Options

`config :email_validation_phoenix, options: [...]` (read once by `default/0`) or `EmailValidationPhoenix.new/1`:

| Option | Default | What it does |
|---|---|---|
| `:api_key` | `EV_API_KEY` | your key (keys need the "Validate addresses" permission); none, or one with a space inside: every check is unchecked (`:no_key`) |
| `:region` | `EV_REGION`, else `:us` | `:eu` sends checks to `https://api-eu.email-validation.org` (EU data residency; same key and credits); with any other `EV_REGION` than `us` and `eu`, a blank one too, nothing is checked (`:bad_region`) |
| `:stop_on` | `[:invalid, :disposable]` | any of `:invalid`, `:disposable`, `:catch_all`, `:unknown`; `[]` stops nothing |
| `:stop_on_remove` | `false` | `true` also stops every other address with the action `remove`, but never an `unknown` |
| `:fail_open` | `true` | `false`: a check that cannot finish adds the `unavailable` error |
| `:timeout_ms` | `8000` | how long a check may take; nothing is retried |
| `:api_timeout` | `5` | seconds our API may spend on the check (5 to 15); with more than 5, keep `:timeout_ms` a few seconds above it |
| `:messages` | the package's | your own sentences, by verdict (`:invalid`, `:disposable`, `:catch_all`, `:unknown`, `:refused`, `:unavailable`) |
| `:on_result` | none | a function called with each outcome (no address, no key); its errors are ignored |

A wrong option raises `ArgumentError`, at the first check. To see it when the app starts, call
`EmailValidationPhoenix.default()` in `start/2` of your `application.ex`. A key that cannot be used raises nothing: one log
line says so, and the app needs a restart once it is set right. After a 429 or 503, no check is sent for the `Retry-After` time (30 seconds
without one, at most 300), shared by every request of the checker (`default/0` keeps one for the node).

Not yet tried in a real Phoenix app: tell us how it goes, support@email-validation.org.

## Licence

MIT (see `LICENSE`).

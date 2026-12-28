# Changelog

All notable changes to `email_validation_phoenix`. Semantic Versioning.

## [1.0.8] - 2026-12-28

- The Elixir SDK: the first bulk example raises an error with the job's status when the job has no results.

## [1.0.7] - 2026-12-27

- Knows our reason `unspecified`: the address is invalid, the exact cause is not known. The action is `remove`.

## [1.0.6] - 2026-12-25

- The Elixir SDK: the example for a bulk job shows how many addresses the list has, and starts the job in a
  step of its own.

## [1.0.5] - 2026-12-25

- Security fixes. Please update to 1.0.5: run `mix deps.update email_validation_phoenix`.

## [1.0.4] - 2026-12-25

- The Elixir SDK: the example that saves the rows with the status `valid` names its file `status-valid.csv`.
  Such a row can still have the action `remove`: mail only the rows whose `ev_action` is `send`.

## [1.0.3] - 2026-12-25

- Security fixes. Please update to 1.0.3: run `mix deps.update email_validation_phoenix`.

## [1.0.1] - 2026-12-24

- Security fixes. Please update to 1.0.1: run `mix deps.update email_validation_phoenix`.

## [1.0.0] - 2026-12-23

First version, under the MIT licence.

- `EmailValidationPhoenix.validator/1`: the function `Ecto.Changeset.validate_change/3` takes; a stopped address
  adds `{message, code: "email_<verdict>", validation: :email_validation}` to the field.
- `EmailValidationPhoenix.check/2`: the check on its own, returning an `EmailValidationPhoenix.Outcome`.
- `EmailValidationPhoenix.new/1` and `default/0` (from the app config): the checker, with its pause after a 429 or
  503.
- `EV_REGION` that is set to anything but `us` or `eu`, a blank value too: nothing is checked, and one log line says so.
- Stops `invalid` and `disposable` by default, and with `stop_on_remove: true` every address with the action `remove`; fails open; never retried; never logs the address or the key.

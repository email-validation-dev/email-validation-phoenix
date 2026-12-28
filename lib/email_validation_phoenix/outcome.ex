defmodule EmailValidationPhoenix.Outcome do
  @moduledoc """
  What one check found and decided. It never holds the address or the key (`did_you_mean` is a suggested correction:
  show it, do not log it).

    * `stop`: whether the address is refused.
    * `checked`: whether our API answered with a result (`status` is then set).
    * `status`, `reason`, `action`, `disposable`, `did_you_mean`, `request_id`: from the answer.
    * `unchecked`: why no result decided it (`:no_email`, `:malformed`, `:no_key`, `:bad_region`, `:paused`,
      `:timeout`, `:network_error`, `:redirect`, `:api_error`, `:unexpected_response`, `:unexpected_error`), else `nil`.
    * `error`: `%{code: ..., http_status: ...}` for `:api_error`.
    * `verdict`, `code`, `message`: when stopped (`:invalid`, `:disposable`, `:catch_all`, `:unknown`,
      `:refused` or `:unavailable`; `"email_<verdict>"`; the sentence for the person).
  """

  defstruct stop: false,
            checked: false,
            status: nil,
            reason: nil,
            action: nil,
            disposable: false,
            did_you_mean: nil,
            request_id: nil,
            unchecked: nil,
            error: nil,
            verdict: nil,
            code: nil,
            message: nil

  @type t :: %__MODULE__{
          stop: boolean(),
          checked: boolean(),
          status: String.t() | nil,
          reason: String.t() | nil,
          action: String.t() | nil,
          disposable: boolean(),
          did_you_mean: String.t() | nil,
          request_id: String.t() | nil,
          unchecked: atom() | nil,
          error: %{code: String.t(), http_status: non_neg_integer()} | nil,
          verdict: atom() | nil,
          code: String.t() | nil,
          message: String.t() | nil
        }
end

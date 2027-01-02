defmodule Chathams.Directory.Entry do
  @moduledoc """
  One person as the Directory returns them: the sid and the details Chathams
  copies when importing.

  `first_name` and `last_name` are nil only when the Directory record lacks
  them; `email` is nil when the record has no `mail` attribute.
  """

  @enforce_keys [:sid]
  defstruct [:sid, :first_name, :last_name, :email]

  @type t :: %__MODULE__{
          sid: String.t(),
          first_name: String.t() | nil,
          last_name: String.t() | nil,
          email: String.t() | nil
        }
end

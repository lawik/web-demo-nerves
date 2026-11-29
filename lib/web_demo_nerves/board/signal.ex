defmodule WebDemoNerves.Board.Signal do
  @moduledoc false
  # An :erl_signal_server handler that passes SIGUSR2 on to the board, which
  # arms its buttons (see WebDemoNerves.Board).
  @behaviour :gen_event

  @impl :gen_event
  def init(board), do: {:ok, board}

  @impl :gen_event
  def handle_event(:sigusr2, board) do
    send(board, :sigusr2)
    {:ok, board}
  end

  def handle_event(_signal, board), do: {:ok, board}

  @impl :gen_event
  def handle_call(_request, board), do: {:ok, :ok, board}
end

defmodule ExSystolic.Incremental.ErrorTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Incremental.Error

  test "the message names the node when there is one" do
    assert Exception.message(Error.new(:pe_error, node: :a, details: :boom)) ==
             "incremental error :pe_error at :a: :boom"

    assert Exception.message(Error.new(:stale_epoch, details: {1, 2})) ==
             "incremental error :stale_epoch: {1, 2}"
  end
end

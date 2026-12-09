# Regenerates the four UI palette surfaces from scripts/tokens.json.
#
#   mix tokens                            # write
#   mix run scripts/gen_tokens.exs --check # verify (CI / token_sync_test)
Code.require_file("tokens_gen.exs", __DIR__)

Chronos.Tokens.main(System.argv())

# Regenerates the four UI palette surfaces from scripts/tokens.json.
#
#   mix tokens                            # write
#   mix tokens.check                      # verify without booting the app
Code.require_file("tokens_gen.exs", __DIR__)

Chronos.Tokens.main(System.argv())

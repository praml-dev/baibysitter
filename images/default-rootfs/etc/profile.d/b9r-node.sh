# Login shells may reset the PATH inherited from the workspace image.
case ":$PATH:" in
    *:/opt/nvm/current/bin:*) ;;
    *) PATH="/opt/nvm/current/bin:$PATH" ;;
esac
export PATH

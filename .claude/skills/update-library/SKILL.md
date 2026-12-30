---
name: update-library
description: Take a new version of rootshell-vnc into Vendor/ and keep the changes of MacRein. Use when a new version of the library is out or one of its fixes is needed.
---

# Update rootshell-vnc

`Vendor/rootshell-vnc` is a copy with changes. `Vendor/README.md` names its version and every change.

1. Read what is new between the two versions. Look for what replaces one of our changes: then drop ours.
2. In a branch `feature/rootshell-vnc-<version>` fetch both commits and apply the difference between them:

   ```bash
   git fetch https://github.com/kitknox/rootshell-vnc.git <old> <new>
   git diff --binary <old> <new> -- . ':!Examples' ':!Packages' ':!Tools' ':!Sources/rootshellVNC/Resources' | git apply --3way --directory=Vendor/rootshell-vnc
   ```

3. Solve conflicts so that every change in `Vendor/README.md` still holds. The strict checks of login, encryption and files must not get weaker.
4. Write the new version and commit into `Vendor/README.md`, and the version of the library and of its dependencies into `THIRD_PARTY_NOTICES.txt`.
5. `scripts/check-repo.py`, `scripts/test.sh`, then the whole skill `live-checks`.

A change that others can use too is offered to the author as a pull request, if the owner agrees. For a security problem
ask the owner first how it goes to the author.

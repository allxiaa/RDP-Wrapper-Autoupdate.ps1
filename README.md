# RDP-Wrapper-Autoupdate.ps1
Autoupdate.ps1 for RDP Wrapper Library

## Automatic RDP Wrapper installer and updater (PowerShell).
    Supports Windows 8.1 and above. Highly compatible with PS 4.0 up to 7.x

First searches locally in the folder for file **rdpwrap_new.ini** then requests it from the web
```mermaid
graph LR
A[PowerShell] -- searches --> B((Locally 
rdpwrap_new.ini))
B -- not found? web request--> D{Web 
rdpwrap.ini}
```

### Example folder:
- `RDPWInst.exe`
- `rdpwrap.dll`
- `Autoupdate.ps1`
- `rdpwrap_new.ini`


#### Autoupdate.ps1 Options:

***TaskAdd***
>    Register this script as a Task Scheduler job (runs at system startup as SYSTEM).

***TaskRemove***
>    Remove the Task Scheduler startup job.

***Uninstall***
>    Completely uninstall RDP Wrapper, remove startup tasks and clean registry keys.

***TaskRun*** 
>    Internal switch used by Task Scheduler to trigger a startup delay.

```text
    .\autoupdate.ps1
    .\autoupdate.ps1 -TaskAdd
    .\autoupdate.ps1 -TaskRemove
    .\autoupdate.ps1 -Uninstall
```
![Screen1 ](Screen_sample.png)

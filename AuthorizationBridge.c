/*
 * AuthorizationBridge.c
 *
 * The current Swift SDK marks AuthorizationExecuteWithPrivileges unavailable
 * even though macOS still provides it for legacy installer-style operations.
 * Keep the compatibility call in this small C bridge so the application can
 * use native Authorization Services instead of AppleScript's authorization UI.
 * The caller supplies fixed tool paths and arguments. Passwords never cross
 * this boundary.
 */

#include <Security/Authorization.h>
#include <Security/AuthorizationTags.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>

static void clear_output(char *output, size_t output_size)
{
    if (output != NULL && output_size > 0)
        output[0] = '\0';
}

/*
 * Ask SecurityAgent for the administrator right, then execute one fixed tool
 * as root. The authorization dialog is owned by macOS, so it can offer Touch
 * ID on supported Macs and its normal password fallback remains available.
 *
 * Return value is an Authorization Services OSStatus. exit_status receives the
 * child exit code when the tool was launched. output receives tool diagnostics.
 */
int32_t owlid_run_authorized(const char *tool_path,
                             const char *prompt,
                             char *const *arguments,
                             int32_t *exit_status,
                             char *output,
                             size_t output_size)
{
    clear_output(output, output_size);
    if (exit_status != NULL)
        *exit_status = -1;
    if (tool_path == NULL || arguments == NULL || exit_status == NULL ||
        output == NULL || output_size == 0)
        return errAuthorizationInvalidPointer;

    AuthorizationRef authorization = NULL;
    OSStatus status = AuthorizationCreate(NULL,
                                          kAuthorizationEmptyEnvironment,
                                          kAuthorizationFlagDefaults,
                                          &authorization);
    if (status != errAuthorizationSuccess)
        return status;

    AuthorizationItem right = {
        kAuthorizationRightExecute,
        strlen(tool_path),
        (void *)tool_path,
        0
    };
    AuthorizationRights rights = { 1, &right };

    AuthorizationItem prompt_item = {
        kAuthorizationEnvironmentPrompt,
        prompt != NULL ? strlen(prompt) : 0,
        (void *)prompt,
        0
    };
    AuthorizationEnvironment environment = {
        prompt != NULL ? 1U : 0U,
        prompt != NULL ? &prompt_item : NULL
    };

    status = AuthorizationCopyRights(authorization,
                                     &rights,
                                     prompt != NULL ? &environment : NULL,
                                     kAuthorizationFlagInteractionAllowed |
                                         kAuthorizationFlagExtendRights |
                                         kAuthorizationFlagPreAuthorize,
                                     NULL);
    if (status != errAuthorizationSuccess) {
        AuthorizationFree(authorization, kAuthorizationFlagDestroyRights);
        return status;
    }

    FILE *communication_pipe = NULL;
    status = AuthorizationExecuteWithPrivileges(authorization,
                                                tool_path,
                                                kAuthorizationFlagDefaults,
                                                arguments,
                                                &communication_pipe);
    if (status != errAuthorizationSuccess) {
        AuthorizationFree(authorization, kAuthorizationFlagDestroyRights);
        return status;
    }

    /* The legacy API writes the launched process ID as the first line. */
    long child_pid = -1;
    if (communication_pipe != NULL) {
        char pid_line[64] = { 0 };
        if (fgets(pid_line, sizeof(pid_line), communication_pipe) != NULL) {
            char *end = NULL;
            child_pid = strtol(pid_line, &end, 10);
            if (end == pid_line || child_pid <= 0)
                child_pid = -1;
        }

        size_t used = 0;
        while (used + 1 < output_size) {
            size_t count = fread(output + used, 1, output_size - used - 1,
                                 communication_pipe);
            used += count;
            if (count == 0)
                break;
        }
        output[used] = '\0';
        fclose(communication_pipe);
    }

    if (child_pid > 0) {
        int wait_status = 0;
        if (waitpid((pid_t)child_pid, &wait_status, 0) == (pid_t)child_pid) {
            if (WIFEXITED(wait_status))
                *exit_status = (int32_t)WEXITSTATUS(wait_status);
            else if (WIFSIGNALED(wait_status))
                *exit_status = (int32_t)(128 + WTERMSIG(wait_status));
        }
    } else {
        /*
         * Newer macOS releases may close this pipe without writing the PID
         * line used by older SecurityAgent versions. Reaching EOF means the
         * launched tool has finished. Callers verify the system state or the
         * installed helper after this transport-only success.
         */
        *exit_status = 0;
    }

    AuthorizationFree(authorization, kAuthorizationFlagDestroyRights);
    return errAuthorizationSuccess;
}

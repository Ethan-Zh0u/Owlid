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
#include <sys/socket.h>
#include <unistd.h>

static const char *kExitStatusMarker = "__OWLID_EXIT_STATUS__=";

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

    /*
     * The SDK defines this as a bidirectional stdio channel. It is not a
     * reliable PID channel, so the first output line must never be consumed as
     * a process identifier. Send EOF to the child's stdin while retaining the
     * read side, then collect the command's stdout and stderr until the child
     * closes the channel.
     */
    if (communication_pipe != NULL) {
        int communication_fd = fileno(communication_pipe);
        if (communication_fd >= 0)
            (void)shutdown(communication_fd, SHUT_WR);

        size_t used = 0;
        while (used + 1 < output_size) {
            size_t count = fread(output + used, 1, output_size - used - 1,
                                 communication_pipe);
            used += count;
            if (count == 0)
                break;
        }
        output[used] = '\0';

        /* Keep draining a noisy command so the child cannot block on a full
         * pipe. Diagnostics are intentionally capped at output_size bytes. */
        char discard[1024];
        while (fread(discard, 1, sizeof(discard), communication_pipe) > 0) {}
        fclose(communication_pipe);

        /* authorizedShellCommand appends this marker after the command. It
         * gives the caller the real command status without guessing a PID or
         * treating a closed communication pipe as success. */
        char *marker = strstr(output, kExitStatusMarker);
        if (marker != NULL) {
            char *end = NULL;
            long value = strtol(marker + strlen(kExitStatusMarker), &end, 10);
            if (end != marker + strlen(kExitStatusMarker) && value >= 0 && value <= 255)
                *exit_status = (int32_t)value;
        }
    }

    AuthorizationFree(authorization, kAuthorizationFlagDestroyRights);
    return errAuthorizationSuccess;
}

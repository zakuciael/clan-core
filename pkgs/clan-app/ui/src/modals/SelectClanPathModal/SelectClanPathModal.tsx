import { Modal } from "../../components/Modal/Modal";
import { createSignal, onMount } from "solid-js";
import { TextInput } from "@/src/components/Form/TextInput";
import { Button } from "@/src/components/Button/Button";
import { Alert } from "@/src/components/Alert/Alert";
import { addClanURI, setActiveClanURI } from "@/src/stores/clan";
import client from "@api/clan/client";

interface SelectClanPathModalProps {
  onClose: () => void;
  onSelect: (path: string) => void;
}

export const SelectClanPathModal = (props: SelectClanPathModalProps) => {
  const [path, setPath] = createSignal("");
  const [error, setError] = createSignal<string | undefined>();
  const [loading, setLoading] = createSignal(false);
  let inputRef: HTMLInputElement | undefined;

  // Focus the input after the modal is mounted to avoid conflicts with dialog focus management
  onMount(() => {
    requestAnimationFrame(() => {
      inputRef?.focus();
    });
  });

  const handleSubmit = async (e: Event) => {
    e.preventDefault();
    const trimmedPath = path().trim();

    if (!trimmedPath) {
      setError("Please enter a path");
      return;
    }

    setLoading(true);
    setError(undefined);

    // Validate the clan path
    const res = await client.post("check_clan_valid", {
      body: {
        flake: {
          identifier: trimmedPath,
        },
      },
    });

    setLoading(false);

    if (res.status === "error") {
      setError(res.errors[0]?.message || "Failed to validate clan path");
      return;
    }

    if (res.data !== true) {
      setError("The specified path is not a valid clan directory");
      return;
    }

    // Add the clan and set it as active
    addClanURI(trimmedPath);
    setActiveClanURI(trimmedPath);
    props.onSelect(trimmedPath);
  };

  return (
    <Modal title="Select Clan" open onClose={props.onClose}>
      <form
        onSubmit={handleSubmit}
        style={{ display: "flex", "flex-direction": "column", gap: "1rem" }}
      >
        {error() && (
          <Alert type="error" icon="Info" title="Error" description={error()} />
        )}

        <TextInput
          label="Clan Path"
          description="Enter the full path to your existing clan directory"
          required
          value={path()}
          onChange={setPath}
          input={{
            placeholder: "/path/to/your/clan",
            ref: (el: HTMLInputElement) => (inputRef = el),
          }}
        />

        <div
          style={{
            display: "flex",
            gap: "0.5rem",
            "justify-content": "flex-end",
          }}
        >
          <Button
            hierarchy="secondary"
            onClick={props.onClose}
            disabled={loading()}
          >
            Cancel
          </Button>
          <Button type="submit" hierarchy="primary" loading={loading()}>
            Select
          </Button>
        </div>
      </form>
    </Modal>
  );
};
